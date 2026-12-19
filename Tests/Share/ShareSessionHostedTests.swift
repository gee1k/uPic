import Foundation
import Darwin
import Network
import UniformTypeIdentifiers
import XCTest
import UPicData
import UPicDomain
import UPicEngine
import UPicPlugins
@testable import UPicUI

/// Requires an app-hosted test target with a strict local StoreKit fixture.
/// Synthetic trial transactions use Xcode only; no real account or charge.
/// Every library is isolated and upload requests go exclusively to loopback.
final class ShareSessionHostedTests: XCTestCase {
    @MainActor func testClosingFailedSharePreservesMainAppsActiveRetryAndItsOriginalPresentation() async throws {
        let fixture = try HostedShareFixture()
        addTeardownBlock { try await fixture.clean() }
        try await fixture.prepare()
        _ = try await fixture.destination("Attempt isolation target")
        let generation = try await fixture.model.store.accountGeneration()
        let context = HostedShareContext(files: [try fixture.file("retry.bin")])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        XCTAssertTrue(session.canSubmit)
        session.submit()
        try await waitUntil("Original share request") {
            session.phase == .submitted && fixture.server.requestCount == 1
        }
        let id = try XCTUnwrap(session.jobIDs.first)
        try fixture.server.respondToLatestRequest(status: 403)
        try await waitForStore("Original share failure and released task lock") {
            try await fixture.model.store.snapshot().jobs.first { $0.id == id }?.state == .failed
                && fixture.taskIsReleased(id)
        }
        await fixture.model.refresh()
        session.observeJobs()
        let original = try XCTUnwrap(session.ownJobs.first)
        XCTAssertEqual(original.state, .failed)

        // A distinct native transfer models the main app's process. It shares
        // the durable library and receipts, not the share's in-memory grants.
        let appTransfer = try NativeTransfer(directory: fixture.model.store.directory.appendingPathComponent("Receipts"))
        let app = UploadCoordinator(store: fixture.model.store, catalog: fixture.model.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.model.catalog), transfer: appTransfer)
        try await app.retry(id, expectedGeneration: generation)
        try await waitUntil("Main app retry is held by the HTTP server") { fixture.server.requestCount == 2 }
        await fixture.model.refresh()
        session.observeJobs()
        let retry = try XCTUnwrap(fixture.model.jobs.first { $0.id == id })
        XCTAssertEqual(retry.state, .uploading)
        XCTAssertNotEqual(retry.executionAttemptID, original.executionAttemptID)
        XCTAssertEqual(session.ownJobs, [original])

        await session.close()
        XCTAssertEqual(context.completions, 1)
        XCTAssertEqual(session.phase, .finished)
        let afterClose = try await fixture.model.store.snapshot().jobs.first { $0.id == id }
        XCTAssertEqual(afterClose?.state, .uploading)
        XCTAssertEqual(afterClose?.executionAttemptID, retry.executionAttemptID)
        try fixture.server.respondToLatestRequest(status: 200)
        try await waitForStore("Main app retry succeeds after old share closes") {
            try await fixture.model.store.snapshot().jobs.first { $0.id == id }?.state == .succeeded
                && fixture.taskIsReleased(id)
        }
        await fixture.model.refresh()
        session.observeJobs()
        XCTAssertEqual(session.ownJobs, [original])
        XCTAssertEqual(fixture.model.records.map(\.id), [id])
        let ownedResults = await fixture.model.uploader.ownedResultJobIDs(in: generation)
        XCTAssertTrue(ownedResults.isEmpty)
    }

    @MainActor func testSubmissionCapturesTargetAndCloseCancelsOnlyItsOwnBatch() async throws {
        let fixture = try HostedShareFixture()
        addTeardownBlock { try await fixture.clean() }
        try await fixture.prepare()
        let firstTarget = try await fixture.destination("First target")
        let secondTarget = try await fixture.destination("Second target")
        fixture.model.selectedDestinationID = firstTarget.id
        let generation = try await fixture.model.store.accountGeneration()
        let unrelated = UploadJob(destination: firstTarget, pluginVersion: "1.0.0", filename: "unrelated.bin",
                                  stagedFileName: "unrelated.bin", objectKey: "unrelated.bin")
        try await fixture.model.store.saveJob(unrelated, expectedGeneration: generation)
        let first = try fixture.file("first.bin"), second = try fixture.file("second.bin")
        let context = HostedShareContext(files: [first, second])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        XCTAssertTrue(session.canSubmit)
        let preparedCopies = session.files

        session.submit()
        XCTAssertEqual(session.phase, .submitting)
        // A picker or another observer changing selection after the button tap
        // must not redirect an already captured batch.
        fixture.model.selectedDestinationID = secondTarget.id
        XCTAssertEqual(session.submissionTarget, firstTarget)
        XCTAssertEqual(session.selectedDestination, firstTarget)
        try await waitUntil("Share admission and loopback request") {
            session.phase == .submitted && fixture.server.requestCount > 0
        }
        XCTAssertEqual(session.jobIDs.count, 2)
        XCTAssertEqual(session.jobGeneration, generation)
        let admitted = try await fixture.model.store.snapshot(expectedGeneration: generation).jobs
            .filter { session.jobIDs.contains($0.id) }.sorted { $0.position < $1.position }
        XCTAssertEqual(admitted.map(\.filename), ["first.bin", "second.bin"])
        XCTAssertEqual(Set(admitted.map { $0.destination.id }), [firstTarget.id])
        XCTAssertEqual(Set(admitted.map(\.batchID)).count, 1)
        // A sync removing the old destination must not relabel this in-flight
        // batch with the replacement selected in the current library.
        try await fixture.model.store.deleteDestination(id: firstTarget.id, expectedGeneration: generation)
        await fixture.model.refresh()
        XCTAssertEqual(fixture.model.selectedDestinationID, secondTarget.id)
        XCTAssertEqual(session.selectedDestination, firstTarget)
        XCTAssertNil(session.targetIssue)
        context.observeCompletion {
            for file in preparedCopies { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
        }

        await session.close()
        XCTAssertEqual(context.completions, 1)
        XCTAssertEqual(session.phase, .finished)
        let after = try await fixture.model.store.snapshot(expectedGeneration: generation).jobs
        XCTAssertEqual(after.filter { session.jobIDs.contains($0.id) }.map(\.state), [.cancelled, .cancelled])
        XCTAssertEqual(after.first { $0.id == unrelated.id }, unrelated)
        XCTAssertEqual(try Data(contentsOf: first), HostedShareFixture.payload)
        await session.close()
        XCTAssertEqual(context.completions, 1)
    }

    @MainActor func testImmediateCloseAwaitsSubmissionAndCannotLeaveLateJobs() async throws {
        let fixture = try HostedShareFixture()
        addTeardownBlock { try await fixture.clean() }
        try await fixture.prepare()
        _ = try await fixture.destination("Cancel before admission")
        let source = try fixture.file("cancel-before-admission.bin")
        let context = HostedShareContext(files: [source])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        XCTAssertTrue(session.canSubmit)
        let preparedCopies = session.files
        let generation = try await fixture.model.store.accountGeneration()
        context.observeCompletion {
            for file in preparedCopies { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
        }

        // Both calls begin on MainActor without a yield between them. Close
        // cancels the stored submission task before its admission work starts.
        session.submit()
        XCTAssertEqual(session.phase, .submitting)
        await session.close()
        XCTAssertEqual(context.completions, 1)
        XCTAssertEqual(session.phase, .finished)
        XCTAssertTrue(session.jobIDs.isEmpty)
        let snapshot = try await fixture.model.store.snapshot(expectedGeneration: generation)
        XCTAssertTrue(snapshot.jobs.isEmpty)
        XCTAssertEqual(fixture.server.requestCount, 0)
        // Completion is the lifecycle boundary; a later scheduler pass must
        // not discover work that escaped the cancelled submission.
        await fixture.model.uploader.runPending()
        let after = try await fixture.model.store.snapshot(expectedGeneration: generation)
        XCTAssertTrue(after.jobs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), HostedShareFixture.payload)
    }

    @MainActor func testAccountSwitchDuringUploadAllowsCloseWithoutCancellingCollidingNewAccountJob() async throws {
        let fixture = try HostedShareFixture()
        addTeardownBlock { try await fixture.clean() }
        try await fixture.prepare()
        try await fixture.model.store.activateCloudAccount("hosted-share-synthetic-account-A")
        _ = try await fixture.destination("Account A target")
        let oldGeneration = try await fixture.model.store.accountGeneration()
        let source = try fixture.file("account-A.bin")
        let context = HostedShareContext(files: [source])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        XCTAssertTrue(session.canSubmit)
        session.submit()
        try await waitUntil("Account A upload admission") {
            session.phase == .submitted && fixture.server.requestCount > 0
        }
        let capturedID = try XCTUnwrap(session.jobIDs.first)
        XCTAssertEqual(session.jobGeneration, oldGeneration)

        try await fixture.model.store.activateCloudAccount("hosted-share-synthetic-account-B")
        let newGeneration = try await fixture.model.store.accountGeneration()
        XCTAssertNotEqual(newGeneration, oldGeneration)
        let newTarget = Destination(name: "Account B private target", pluginID: "test.unrelated")
        let newJob = UploadJob(id: capturedID, destination: newTarget, pluginVersion: "1.0.0", filename: "account-B.bin",
                               stagedFileName: "account-B.bin", objectKey: "account-B.bin")
        try await fixture.model.store.saveJob(newJob, expectedGeneration: newGeneration)
        await fixture.model.refresh()
        await session.generationChanged(to: newGeneration)
        XCTAssertEqual(session.phase, .accountChanged)
        XCTAssertTrue(session.ownJobs.isEmpty)
        XCTAssertFalse(session.canSubmit)
        XCTAssertTrue(session.message?.contains("账户已变化") == true)
        await session.close()

        XCTAssertEqual(context.completions, 1)
        XCTAssertEqual(session.phase, .finished)
        let current = try await fixture.model.store.snapshot(expectedGeneration: newGeneration)
        XCTAssertEqual(current.jobs, [newJob])
        XCTAssertTrue(current.records.isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), HostedShareFixture.payload)
    }

    @MainActor private func waitUntil(_ description: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for \(description)")
                throw HostedShareFailure.timeout
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor private func waitForStore(_ description: String, condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while try await !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for \(description)")
                throw HostedShareFailure.timeout
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private enum HostedShareFailure: Error { case timeout, invalidPort, trialUnavailable, noRequest }

@MainActor private final class HostedShareFixture {
    static let payload = Data(repeating: 0x3a, count: 32 * 1024)
    let directory: URL
    private var retainedModel: AppModel?
    private weak var retainedStore: LibraryStore?
    var model: AppModel {
        guard let retainedModel else { preconditionFailure("Fixture is already closed") }
        return retainedModel
    }
    let server: HoldingLoopbackServer
    private var storeKitFixture: LocalStoreKitFixture?
    private var mainAppEntitlements: Entitlements?

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicHostedShare-\(UUID())")
        let model = try AppModel(directory: directory.appendingPathComponent("library-\(UUID())"),
                                 checkpoints: MemoryUploadCheckpointStore(), executionScope: .newJobsOnly,
                                 entitlementSource: .sharedSnapshot)
        retainedModel = model
        retainedStore = model.store
        server = try HoldingLoopbackServer()
    }

    func prepare() async throws {
        storeKitFixture = try await LocalStoreKitFixture()
        try await server.start()
        let packageRoot = directory.appendingPathComponent("fixture.upicplugin")
        try FileManager.default.createDirectory(at: packageRoot, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.share.hosted", name: "Hosted share fixture", version: "1.0.0",
            publisher: "Local tests", description: "Only sends synthetic bytes to loopback",
            endpointFields: ["endpoint"], fields: [.init(id: "endpoint", label: "Endpoint", required: true)])
        try JSONEncoder().encode(manifest).write(to: packageRoot.appendingPathComponent("manifest.json"))
        let script = #"""
        function prepareUpload(ctx) {
          return { url: ctx.config.endpoint + "/upload", method: "PUT", headers: {},
                   body: { kind: "file" }, idempotent: true };
        }
        function finishUpload(ctx) {
          if (ctx.response.status !== 200) throw new Error("Synthetic rejection");
          return { url: "https://example.invalid/share-fixture", remoteID: "synthetic" };
        }
        """#
        try Data(script.utf8).write(to: packageRoot.appendingPathComponent("plugin.js"))
        let package = try await model.catalog.install(from: packageRoot)
        try await model.catalog.setTrusted(package, trusted: true)
        // Do not start model monitoring: tests invoke real submission/close
        // explicitly, and must never discover the app host's own library.
        await model.prepareAutomaticSync()
        // Only the containing app calls StoreKit. The extension consumes the
        // state that a verified Apple transaction publishes to shared Keychain.
        let main = Entitlements(vault: model.vault, productID: model.entitlements.productID,
            trialProductID: model.entitlements.trialProductID)
        mainAppEntitlements = main
        await main.startTrial()
        XCTAssertTrue(main.canUpload, main.message ?? "Main app did not acquire the local trial")
        await model.entitlements.refresh()
        XCTAssertTrue(model.entitlements.isExtensionReader)
        XCTAssertTrue(model.entitlements.products.isEmpty)
        XCTAssertNotNil(model.entitlements.trialStartedAt, model.entitlements.message ?? "Signed fixture trial did not start")
        guard model.entitlements.trialStartedAt != nil, model.entitlements.canUpload else { throw HostedShareFailure.trialUnavailable }
    }

    func destination(_ name: String) async throws -> Destination {
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(Destination(name: name, pluginID: "test.share.hosted",
            configuration: ["endpoint": try server.origin]),
            intent: .create, expectedGeneration: generation)
        await model.refresh()
        model.selectedDestinationID = destination.id
        return destination
    }

    func file(_ name: String) throws -> URL {
        let file = directory.appendingPathComponent(name)
        try Self.payload.write(to: file)
        return file
    }

    func taskIsReleased(_ id: UUID) -> Bool {
        let path = model.store.directory.appendingPathComponent("TaskLocks/\(id.uuidString)").path
        let descriptor = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        // The worker unlinks the lock file after persisting a terminal job.
        guard descriptor >= 0 else { return errno == ENOENT }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        flock(descriptor, LOCK_UN)
        return true
    }

    func clean() async throws {
        server.stop()
        await stopAndReleaseModel()
        storeKitFixture?.reset(); storeKitFixture = nil
        // XCTest teardown runs after the method's local ShareUploadSession has
        // released its model. SwiftData and URLSession can still finish work on
        // other queues; prove the store AND its file descriptors are gone before
        // removing SQLite/WAL files. A timeout preserves evidence and fails.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while try retainedStore != nil || hasOpenFixtureFiles() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Fixture still owns its database or open files; preserving it instead of unlinking a live SQLite store")
                throw HostedShareFailure.timeout
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try FileManager.default.removeItem(at: directory)
    }

    private func stopAndReleaseModel() async {
        guard let model = retainedModel else { return }
        model.stopMonitoring()
        if let generation = try? await model.store.accountGeneration(),
           let snapshot = try? await model.store.snapshot(expectedGeneration: generation) {
            await model.uploader.stopForExpiration(ids: Set(snapshot.jobs.map(\.id)), expectedGeneration: generation)
        }
        await model.uploader.stopForAccountChange()
        await model.entitlements.stopObservingTransactions()
        await mainAppEntitlements?.stopObservingTransactions()
        mainAppEntitlements = nil
        #if os(macOS)
        let platform = SharedCommerceSnapshot.Platform.macOS
        #else
        let platform = SharedCommerceSnapshot.Platform.iOS
        #endif
        try? SharedCommerceStore(vault: model.vault, platform: platform,
            productID: model.entitlements.productID, trialProductID: model.entitlements.trialProductID,
            role: .publisher).clear()
        // Clean only this fixture's verified-transaction snapshot; no production
        // namespace or historical development-trial key is touched.
        retainedModel = nil
    }

    private func hasOpenFixtureFiles() throws -> Bool {
        let prefix = directory.resolvingSymlinksInPath().path + "/"
        // Inspect open descriptors, rather than the process's potentially
        // million-entry descriptor limit. Enumeration errors preserve evidence.
        let descriptors = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd")
            .compactMap(Int32.init)
        for descriptor in descriptors {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let result = path.withUnsafeMutableBufferPointer { fcntl(descriptor, F_GETPATH, $0.baseAddress!) }
            let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            if result == 0 {
                let file = URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self))
                    .resolvingSymlinksInPath().path
                if file.hasPrefix(prefix) { return true }
            }
        }
        return false
    }
}

private final class HostedShareContext: NSExtensionContext, @unchecked Sendable {
    private let items: [NSExtensionItem]
    private let lock = NSLock()
    private var count = 0
    private var observer: (@Sendable () -> Void)?
    init(files: [URL]) {
        let item = NSExtensionItem()
        item.attachments = files.map { NSItemProvider(item: $0 as NSURL, typeIdentifier: UTType.fileURL.identifier) }
        items = [item]
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("Not used by tests") }
    override var inputItems: [Any] { items }
    var completions: Int { lock.withLock { count } }
    func observeCompletion(_ observer: @escaping @Sendable () -> Void) { lock.withLock { self.observer = observer } }
    override func completeRequest(returningItems items: [Any]?, completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        let callback = lock.withLock { count += 1; return observer }
        callback?()
        completionHandler?(false)
    }
}

/// Real HTTP endpoint on 127.0.0.1. It holds responses until the test explicitly
/// replies or closes it, keeping the production URLSession upload in flight.
private final class HoldingLoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "upic.hosted-share.loopback")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var requests = Set<ObjectIdentifier>()
    private var ready = false
    private var startupError: (any Error)?
    private var port: UInt16?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    var requestCount: Int { lock.withLock { requests.count } }
    var origin: String {
        get throws {
            guard let port = lock.withLock({ port }) else { throw HostedShareFailure.invalidPort }
            return "http://127.0.0.1:\(port)"
        }
    }

    func start() async throws {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            lock.withLock {
                switch state {
                case .ready: port = listener.port?.rawValue; ready = true
                case .failed(let error): startupError = error
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            lock.withLock { connections.append(connection) }
            connection.start(queue: queue)
            receive(connection)
        }
        listener.start(queue: queue)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !lock.withLock({ ready }) {
            if let error = lock.withLock({ startupError }) { throw error }
            guard ContinuousClock.now < deadline else { throw HostedShareFailure.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak connection] data, _, complete, error in
            guard let self, let connection else { return }
            if let data, !data.isEmpty { _ = lock.withLock { requests.insert(ObjectIdentifier(connection)) } }
            if !complete, error == nil { receive(connection) }
        }
    }

    func respondToLatestRequest(status: Int) throws {
        guard let connection = lock.withLock({
            connections.last { requests.contains(ObjectIdentifier($0)) }
        }) else { throw HostedShareFailure.noRequest }
        let reason = status == 200 ? "OK" : "Forbidden"
        let response = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        listener.cancel()
        let connections = lock.withLock { let result = self.connections; self.connections.removeAll(); return result }
        for connection in connections { connection.cancel() }
    }
}
