import UPicLocalization
import CoreData
import CloudKit
import Foundation
import SwiftData
import Darwin
import UPicDomain

/// Contexts and persistent models are confined to one synchronous transaction.
/// SwiftData owns storage and mirroring; the lock coordinates app/extension
/// admission, cancellation, account selection, and completion bookkeeping.
final class NativePersistence: @unchecked Sendable {
    struct Partition: Codable, Equatable {
        var id: UUID
        var accountID: String?
        var thumbnailID: UUID
    }
    struct Selection: Codable {
        var version = 1
        var generation = UUID()
        var active: UUID
        var partitions: [Partition]
        var current: Partition { partitions.first { $0.id == active }! }
    }
    private final class WeakReference {
        weak var value: NativePersistence?
        init(_ value: NativePersistence) { self.value = value }
    }
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: WeakReference] = [:]

    static func open(directory: URL, cloudContainerIdentifier: String?, allowsCloudSync: Bool,
                     notificationCenter: NotificationCenter = .default) throws -> NativePersistence {
        try registryLock.withLock {
            let key = directory.standardizedFileURL.resolvingSymlinksInPath().path
                + "|" + (cloudContainerIdentifier ?? "") + "|" + String(allowsCloudSync) + "|" + String(describing: ObjectIdentifier(notificationCenter))
            if let existing = registry[key]?.value { return existing }
            let result = try NativePersistence(directory: directory, cloudContainerIdentifier: cloudContainerIdentifier,
                                               allowsCloudSync: allowsCloudSync, notificationCenter: notificationCenter)
            registry[key] = WeakReference(result)
            return result
        }
    }

    let directory: URL
    let cloudContainerIdentifier: String?
    private let allowsCloudSync: Bool
    private let lock = NSRecursiveLock()
    private var lockDepth = 0
    private let statusLock = NSLock()
    private var status = LibrarySyncStatus()
    private var observedSession: UUID?
    private var activeEvents: Set<UUID> = []
    private var cloudObserver: NSObjectProtocol?
    private var container: ModelContainer?
    private var loadedPartition: UUID?
    private var loadedGeneration: UUID?
    private var loadedWithCloud = false
    private var verifiedAccount: String?
    private var verifiedGeneration: UUID?
    private var verifiedAccountEpoch: UInt64?
    private let accountEventLock = NSLock()
    private var accountEventEpoch: UInt64 = 0
    private var handledAccountEpoch: UInt64 = 0
    private let notificationCenter: NotificationCenter
    private var accountObserver: NSObjectProtocol?
    private var selectionURL: URL { directory.appendingPathComponent("NativeLibrary.json") }
    private var lockURL: URL { directory.appendingPathComponent("NativeLibrary.transaction.lock") }

    private init(directory: URL, cloudContainerIdentifier: String?, allowsCloudSync: Bool,
                 notificationCenter: NotificationCenter) throws {
        self.directory = directory; self.cloudContainerIdentifier = cloudContainerIdentifier
        self.allowsCloudSync = allowsCloudSync
        self.notificationCenter = notificationCenter
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try locked {
            if !FileManager.default.fileExists(atPath: selectionURL.path) {
                let partition = Partition(id: UUID(), accountID: nil, thumbnailID: UUID())
                try writeSelection(Selection(active: partition.id, partitions: [partition]))
            }
            // No CloudKit configuration is enabled until this process verifies
            // the active account. Persisted identity alone is not that proof.
            _ = try loadContainer(for: readSelection())
        }
        accountObserver = notificationCenter.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            // Never wait for a SwiftData transaction on CloudKit's notification
            // thread. Advancing this epoch immediately invalidates its proof.
            self.accountEventLock.withLock { self.accountEventEpoch &+= 1 }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                // Every subsequent access performs this same reconciliation, so
                // a delayed worker cannot leave local writes using an old mirror.
                try? self?.locked { }
            }
        }
    }
    deinit {
        if let cloudObserver { NotificationCenter.default.removeObserver(cloudObserver) }
        if let accountObserver { notificationCenter.removeObserver(accountObserver) }
    }

    var accountEpoch: UInt64 { accountEventLock.withLock { accountEventEpoch } }
    /// Called within the persistence lock; shared by cloud selection and tests.
    func isAccountVerified(_ selection: Selection) -> Bool {
        selection.current.accountID != nil && verifiedAccount == selection.current.accountID
            && verifiedGeneration == selection.generation && verifiedAccountEpoch == accountEpoch
    }

    func syncStatus() -> LibrarySyncStatus { statusLock.withLock { status } }
    func setStatus(_ value: LibrarySyncStatus) { statusLock.withLock { status = value } }

    func readSelection() throws -> Selection {
        try FileRuntimeActivity.checkCurrent()
        let selection = try JSONDecoder().decode(Selection.self, from: Data(contentsOf: selectionURL))
        guard selection.version == 1,
              selection.partitions.contains(where: { $0.id == selection.active }),
              Set(selection.partitions.map(\.id)).count == selection.partitions.count,
              Set(selection.partitions.map(\.accountID)).count == selection.partitions.count else {
            throw LibraryError.unreadableLibrary
        }
        return selection
    }
    private func writeSelection(_ value: Selection) throws {
        try FileRuntimeActivity.checkCurrent()
        try JSONEncoder().encode(value).write(to: selectionURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: selectionURL.path)
    }
    func withSelection<T>(_ body: (Selection) throws -> T) throws -> T { try locked { try body(readSelection()) } }

    /// A fresh context sees other-process writes and system imports. The closure
    /// must return domain values, never the context or a SwiftData model instance.
    func transaction<T>(expectedGeneration: UUID? = nil, _ body: (ModelContext, Selection) throws -> T) throws -> T {
        try locked {
            let selection = try readSelection()
            let epoch = accountEpoch
            if let expectedGeneration, expectedGeneration != selection.generation { throw LibraryError.accountChanged }
            let context = ModelContext(try loadContainer(for: selection))
            context.autosaveEnabled = false
            context.author = "uPic"
            do {
                let result = try body(context, selection)
                try FileRuntimeActivity.checkCurrent()
                guard epoch == accountEpoch else { throw LibraryError.accountChanged }
                if context.hasChanges { try context.save() }
                return result
            } catch { context.rollback(); throw error }
        }
    }

    /// Only the initial anonymous partition may join the first account.
    /// Later account switches select a separate library, without copying data.
    @discardableResult
    func activateAccount(_ identifier: String?, verified: Bool = false, expectedAccountEpoch: UInt64? = nil) throws -> Bool {
        try locked {
            if let expectedAccountEpoch, expectedAccountEpoch != accountEpoch { throw LibraryError.accountChanged }
            var selection = try readSelection()
            let previous = selection.current.accountID
            if previous != identifier {
                verifiedAccount = nil; verifiedGeneration = nil; verifiedAccountEpoch = nil
                unloadContainer()
                if previous == nil && identifier != nil && selection.partitions.count == 1 {
                    selection.partitions[0].accountID = identifier
                } else if let partition = selection.partitions.first(where: { $0.accountID == identifier }) {
                    selection.active = partition.id
                } else {
                    let partition = Partition(id: UUID(), accountID: identifier, thumbnailID: UUID())
                    selection.partitions.append(partition); selection.active = partition.id
                }
                selection.generation = UUID()
                try writeSelection(selection)
            }
            if verified {
                verifiedAccount = identifier; verifiedGeneration = selection.generation
                verifiedAccountEpoch = expectedAccountEpoch ?? accountEpoch
            }
            _ = try loadContainer(for: selection)
            return previous != nil && previous != identifier
        }
    }

    @discardableResult
    func adoptLegacyIdentity(accountID: String?, thumbnailID: UUID, expectedGeneration: UUID) throws -> UUID {
        try locked {
            var selection = try readSelection()
            guard selection.generation == expectedGeneration else { throw LibraryError.accountChanged }
            guard selection.partitions.count == 1, selection.current.accountID == nil else { return selection.generation }
            guard selection.current.accountID != accountID || selection.current.thumbnailID != thumbnailID else { return selection.generation }
            verifiedAccount = nil; verifiedGeneration = nil; verifiedAccountEpoch = nil
            unloadContainer()
            selection.partitions[0].accountID = accountID; selection.partitions[0].thumbnailID = thumbnailID
            selection.generation = UUID()
            try writeSelection(selection)
            return selection.generation
        }
    }

    func suspendMirroring() throws {
        try locked { try suspendMirroringLocked() }
    }

    private func suspendMirroringLocked() throws {
        verifiedAccount = nil; verifiedGeneration = nil; verifiedAccountEpoch = nil
        if loadedWithCloud { unloadContainer() }
        _ = try loadContainer(for: readSelection())
        setStatus(.init(phase: cloudContainerIdentifier == nil || !allowsCloudSync ? .localOnly : .waitingForAccount))
    }

    private func reconcileAccountEvent() throws {
        let epoch = accountEpoch
        guard handledAccountEpoch != epoch else { return }
        // Reopening locally withdraws future mirroring eligibility; this does
        // not claim to cancel framework operations already in flight.
        try suspendMirroringLocked()
        handledAccountEpoch = epoch
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            // Helpers inside a transaction must not acquire a second flock on
            // a separate descriptor: that can deadlock even in one process.
            if lockDepth > 0 {
                try FileRuntimeActivity.checkCurrent()
                guard handledAccountEpoch == accountEpoch else { throw LibraryError.accountChanged }
                return try body()
            }
            return try FileRuntimeActivity.critical(reason: "uPic Library Transaction") { activity in
                let descriptor = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
                guard descriptor >= 0 else { throw LibraryError.unreadableLibrary }
                defer { Darwin.close(descriptor) }
                try activity.acquireLock(descriptor)
                defer { flock(descriptor, LOCK_UN) }
                lockDepth += 1; defer { lockDepth -= 1 }
                try reconcileAccountEvent()
                do {
                    let result = try body()
                    guard handledAccountEpoch == accountEpoch else { throw LibraryError.accountChanged }
                    return result
                } catch {
                    // The operation's context has rolled back before the container
                    // is replaced. A failed reopen remains pending for the next call.
                    try? reconcileAccountEvent()
                    throw error
                }
            }
        }
    }

    private func unloadContainer() {
        statusLock.withLock { observedSession = nil; activeEvents = [] }
        if let cloudObserver { NotificationCenter.default.removeObserver(cloudObserver); self.cloudObserver = nil }
        // No context is retained outside a transaction. Releasing the container
        // and opening the selected partition requires no private Core Data bridge.
        container = nil; loadedPartition = nil; loadedGeneration = nil; loadedWithCloud = false
    }

    private func loadContainer(for selection: Selection) throws -> ModelContainer {
        try FileRuntimeActivity.checkCurrent()
        let cloud = allowsCloudSync && cloudContainerIdentifier != nil && isAccountVerified(selection)
        if let container, loadedPartition == selection.active,
           loadedGeneration == selection.generation, loadedWithCloud == cloud { return container }
        unloadContainer()
        let root = directory.appendingPathComponent("NativeLibraries/\(selection.active.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let librarySchema = Schema([NativeDestination.self, NativeRecord.self, NativePreferences.self])
        let localSchema = Schema([NativeJob.self, NativeMetadata.self])
        let schema = Schema([NativeDestination.self, NativeRecord.self, NativePreferences.self, NativeJob.self, NativeMetadata.self])
        let cloudURL = root.appendingPathComponent("Library.sqlite")
        let library = ModelConfiguration("Library", schema: librarySchema, url: cloudURL,
            cloudKitDatabase: cloud ? .private(cloudContainerIdentifier!) : .none)
        let local = ModelConfiguration("Local", schema: localSchema, url: root.appendingPathComponent("Local.sqlite"),
            cloudKitDatabase: .none)
        if cloud { observeEvents(for: cloudURL) }
        do {
            let result = try ModelContainer(for: schema, configurations: [library, local])
            container = result; loadedPartition = selection.active
            loadedGeneration = selection.generation; loadedWithCloud = cloud
            statusLock.withLock {
                // If setup emitted a matching event synchronously, preserve it.
                if !cloud || observedSession == nil {
                    status = .init(phase: cloud ? .ready : cloudContainerIdentifier == nil || !allowsCloudSync ? .localOnly : .waitingForAccount)
                }
            }
            return result
        } catch {
            unloadContainer()
            setStatus(.init(phase: .error, message: L10n.tr("无法打开资料库，原数据已保留。")))
            throw error
        }
    }

    /// SwiftData exposes no CloudKit delivery acknowledgement. Treat public
    /// Core Data mirroring events as supplemental observations only when their
    /// public container and store URL identify this exact active library.
    private func observeEvents(for libraryURL: URL) {
        let session = UUID()
        statusLock.withLock {
            observedSession = session; activeEvents = []
            status = .init(phase: .ready)
        }
        let expectedURL = libraryURL.standardizedFileURL.resolvingSymlinksInPath()
        cloudObserver = NotificationCenter.default.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil, queue: nil) { [weak self] notification in
                guard let self,
                      let source = notification.object as? NSPersistentCloudKitContainer,
                      let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                        as? NSPersistentCloudKitContainer.Event,
                      source.persistentStoreCoordinator.persistentStores.contains(where: {
                          $0.identifier == event.storeIdentifier
                            && $0.url?.standardizedFileURL.resolvingSymlinksInPath() == expectedURL
                      }) else { return }
                self.statusLock.withLock {
                    guard self.observedSession == session else { return }
                    if event.endDate == nil {
                        self.activeEvents.insert(event.identifier)
                        self.status.phase = .syncing; self.status.message = nil
                    } else {
                        self.activeEvents.remove(event.identifier)
                        if event.succeeded {
                            self.status.phase = self.activeEvents.isEmpty ? .ready : .syncing
                            self.status.message = nil
                            if event.type == .export { self.status.lastExport = event.endDate }
                            if event.type == .import { self.status.lastImport = event.endDate }
                        } else {
                            self.status.phase = .error
                            self.status.message = L10n.tr("iCloud 暂时无法完成同步。数据已保存在本机，系统会自动重试。")
                        }
                    }
                }
            }
    }
}
