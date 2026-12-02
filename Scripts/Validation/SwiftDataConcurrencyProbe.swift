// Standalone, offline SwiftData concurrency regression. This is not a production
// persistence adapter. See docs/development.md for local verification commands.
// All loaded stores disable CloudKit, and only synthetic credentials are used.
import Foundation
import SwiftData
import Darwin

@Model final class ProbeDestination {
    var id: String = "destination"
    var name: String = "initial"
    @Attribute(.allowsCloudEncryption) var fullData: Data? = nil
    var revision: Int = 0
    init(name: String, fullData: Data) { self.name = name; self.fullData = fullData }
}
@Model final class ProbeJob {
    var id: String = "job"
    var state: String = "queued"
    var snapshot: Data = Data()
    init(snapshot: Data) { self.snapshot = snapshot }
}
struct ProbeFailure: Error { let message: String }
func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw ProbeFailure(message: message) }
    print("PASS " + message)
}
func locked<T>(_ root: URL, _ body: () throws -> T) throws -> T {
    let fd = open(root.appendingPathComponent("transaction.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { flock(fd, LOCK_UN); close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
    return try body()
}
func container(_ root: URL) throws -> ModelContainer {
    let cloud = ModelConfiguration("Cloud", schema: Schema([ProbeDestination.self]), url: root.appendingPathComponent("Cloud.sqlite"), cloudKitDatabase: .none)
    let local = ModelConfiguration("Local", schema: Schema([ProbeJob.self]), url: root.appendingPathComponent("Local.sqlite"), cloudKitDatabase: .none)
    return try ModelContainer(for: Schema([ProbeDestination.self, ProbeJob.self]), configurations: [cloud, local])
}
func fresh(_ container: ModelContainer) -> ModelContext {
    let context = ModelContext(container); context.autosaveEnabled = false; return context
}
@main struct Probe {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            throw ProbeFailure(message: "Usage: probe <new-empty-directory>")
        }
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        let marker = root.appendingPathComponent(".upic-swiftdata-probe")
        let markerBytes = Data("uPic isolated SwiftData probe".utf8)
        if args.count > 2 {
            guard ["increment", "cancel"].contains(args[2]),
                  (try? Data(contentsOf: marker)) == markerBytes else {
                throw ProbeFailure(message: "Worker requires a directory created by this probe")
            }
            let c = try container(root)
            if args[2] == "cancel" {
                try locked(root) { let x = fresh(c); let job = try x.fetch(FetchDescriptor<ProbeJob>()).first!; job.state = "cancelled"; try x.save() }
            } else {
                for _ in 0..<20 {
                    try locked(root) { let x = fresh(c); let d = try x.fetch(FetchDescriptor<ProbeDestination>()).first!; d.revision += 1; try x.save() }
                }
            }
            return
        }
        if FileManager.default.fileExists(atPath: root.path) {
            guard try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty else {
                throw ProbeFailure(message: "Refusing to open a nonempty directory; use a new temporary directory")
            }
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try markerBytes.write(to: marker, options: .atomic)
        // Construction is only metadata: do not load or contact this CloudKit database.
        let cloudDescription = ModelConfiguration("CloudProductionShape", schema: Schema([ProbeDestination.self]), url: root.appendingPathComponent("Unopened.sqlite"), cloudKitDatabase: .private("iCloud.example.offline-probe"))
        let groupDescription = ModelConfiguration("SharedShape", schema: Schema([ProbeJob.self]), groupContainer: .identifier("group.example.offline-probe"), cloudKitDatabase: .none)
        _ = cloudDescription; _ = groupDescription
        let a = try container(root), b = try container(root)
        let full = Data(#"{"endpoint":"https://fixture.invalid","secret":"synthetic-only"}"#.utf8)
        let before = fresh(b); try check(try before.fetchCount(FetchDescriptor<ProbeDestination>()) == 0, "B starts empty")
        try locked(root) { let x = fresh(a); x.insert(ProbeDestination(name: "initial", fullData: full)); x.insert(ProbeJob(snapshot: full)); try x.save() }
        let seen = try fresh(b).fetch(FetchDescriptor<ProbeDestination>()).first!
        try check(seen.fullData == full, "fresh context B sees A full configuration with secret")
        try locked(root) { let x = fresh(b); let d = try x.fetch(FetchDescriptor<ProbeDestination>()).first!; d.name = "renamed"; try x.save() }
        try check(try fresh(a).fetch(FetchDescriptor<ProbeDestination>()).first!.name == "renamed", "fresh context A sees B rename")
        #if os(macOS)
        func worker(_ mode: String) throws -> Process {
            let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = [root.path, mode]
            try p.run(); return p
        }
        let w1 = try worker("increment"), w2 = try worker("increment")
        w1.waitUntilExit(); w2.waitUntilExit()
        try check(w1.terminationStatus == 0 && w2.terminationStatus == 0, "concurrent independent processes completed")
        try check(try fresh(a).fetch(FetchDescriptor<ProbeDestination>()).first!.revision == 40, "40 locked cross-process increments have no lost update")
        let stale = try fresh(a).fetch(FetchDescriptor<ProbeJob>()).first!
        try check(stale.state == "queued", "callback captured queued job")
        let cancel = try worker("cancel"); cancel.waitUntilExit()
        let updated = try locked(root) { () -> Bool in
            let x = fresh(a); let latest = try x.fetch(FetchDescriptor<ProbeJob>()).first!
            guard latest.state == "queued" else { return false }
            latest.state = "succeeded"; try x.save(); return true
        }
        try check(!updated && (try fresh(b).fetch(FetchDescriptor<ProbeJob>()).first!.state) == "cancelled", "fresh-context CAS refuses late callback after process cancellation")
        #endif
        try check(a.configurations.count == 2, "separate model configurations loaded")
        print("SUCCESS root=\(root.path)")
    }
}
