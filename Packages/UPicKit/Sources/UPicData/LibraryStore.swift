import UPicLocalization
import CloudKit
import Darwin
import Foundation
import SwiftData
import UPicDomain

/// The shared app/extension library. SwiftData owns persistence and CloudKit mirroring;
/// this actor owns business invariants, account generations and local upload admission.
public actor LibraryStore {
    public nonisolated let directory: URL
    public nonisolated let stagingDirectory: URL
    public nonisolated let thumbnailsDirectory: URL
    private nonisolated let persistence: NativePersistence
    private let legacyVault: CredentialVault?
    private let allowsCloudSync: Bool
    private var legacyMigrationPending = 0
    private var cleanedObsoleteThumbnails: [UUID: Set<String>] = [:]
    private static let migrationCompleteKey = "legacy-sqlite-v2"
    private static let migrationReadyKey = "legacy-sqlite-v2-ready"
    public static let maximumThumbnailBytes = 2 * 1024 * 1024

    public static func defaultDirectory(appGroupIdentifier: String = "group.svend.uPic") throws -> URL {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            throw LibraryError.unavailableAppGroup
        }
        return root.appendingPathComponent("Next", isDirectory: true)
    }

    public init(directory: URL, cloudContainerIdentifier: String? = nil, legacyVault: CredentialVault? = nil,
                allowsCloudSync: Bool = true) throws {
        try self.init(directory: directory, cloudContainerIdentifier: cloudContainerIdentifier,
                      legacyVault: legacyVault, allowsCloudSync: allowsCloudSync, notificationCenter: .default)
    }

    init(directory: URL, cloudContainerIdentifier: String? = nil, legacyVault: CredentialVault? = nil,
         allowsCloudSync: Bool = true, notificationCenter: NotificationCenter) throws {
        self.directory = directory; self.legacyVault = legacyVault; self.allowsCloudSync = allowsCloudSync
        stagingDirectory = directory.appendingPathComponent("Staging", isDirectory: true)
        thumbnailsDirectory = directory.appendingPathComponent("Thumbnails", isDirectory: true)
        for url in [stagingDirectory, thumbnailsDirectory] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        persistence = try NativePersistence.open(directory: directory, cloudContainerIdentifier: cloudContainerIdentifier,
                                                  allowsCloudSync: allowsCloudSync, notificationCenter: notificationCenter)
        // Migration is performed by the main app, before attaching the cloud mirror. The
        // extension can use an already migrated store, but must never initiate an upgrade.
        if allowsCloudSync {
            legacyMigrationPending = try Self.migrateLegacy(directory: directory, persistence: persistence, vault: legacyVault)
        } else { try Self.requireMigrationReady(directory: directory, persistence: persistence) }

    }

    nonisolated var nativePersistence: NativePersistence { persistence }

    /// Yields in-process library/job/sync/account changes as well as incoming cross-process
    /// Darwin notifications (`libraryChanged` / `jobsChanged`). Unregisters all observers on termination.
    public func changeEvents() -> AsyncStream<LibraryChangeKind> {
        let persistence = self.persistence
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let cancelInProcess = persistence.subscribeChanges { kind in
                continuation.yield(kind)
            }
            let cancelDarwinLibrary = AppGroupNotifications.observe(.libraryChanged) {
                continuation.yield(.library)
            }
            let cancelDarwinJobs = AppGroupNotifications.observe(.jobsChanged) {
                continuation.yield(.jobs)
            }
            continuation.onTermination = { _ in
                cancelInProcess()
                cancelDarwinLibrary()
                cancelDarwinJobs()
            }
        }
    }

    /// Bootstraps the system mirror and verifies the current account. Never uploads or fetches
    /// business records, schedules retries, or represents a user-triggered synchronization.
    public func prepareAutomaticSync() async throws {
        guard let identifier = persistence.cloudContainerIdentifier else {
            if allowsCloudSync { legacyMigrationPending = try Self.migrateLegacy(directory: directory, persistence: persistence, vault: legacyVault) }
            return
        }
        let epoch = persistence.accountEpoch
        let generation = try accountGeneration()
        let container = CKContainer(identifier: identifier)
        let account: CKAccountStatus
        let accountID: String?
        // Catch only CloudKit identity requests. Local migration or persistence
        // failures below must remain visible errors, never a fake offline state.
        do {
            account = try await container.accountStatus()
            accountID = account == .available ? try await container.userRecordID().recordName : nil
        } catch {
            persistence.setStatus(.init(phase: .error, message: L10n.tr("暂时无法连接 iCloud，本机仍可保存和使用配置。")))
            return
        }
        guard epoch == persistence.accountEpoch else { throw LibraryError.accountChanged }
        switch account {
        case .available:
            _ = try prepareAccount(accountID, expectedGeneration: generation, accountEpoch: epoch, verifyForMirroring: true)
        case .noAccount, .restricted:
            _ = try prepareAccount(nil, expectedGeneration: generation, accountEpoch: epoch, verifyForMirroring: false)
            persistence.setStatus(.init(phase: .waitingForAccount, message: L10n.tr("登录 iCloud 后，配置和历史会自动同步。")))
        case .couldNotDetermine, .temporarilyUnavailable:
            persistence.setStatus(.init(phase: .error, message: L10n.tr("暂时无法连接 iCloud，本机仍可保存和使用配置。")))
        @unknown default:
            persistence.setStatus(.init(phase: .waitingForAccount))
        }
    }

    public func syncStatus() -> LibrarySyncStatus {
        var status = persistence.syncStatus()
        if legacyMigrationPending > 0 {
            let note = L10n.tr("部分旧目标或任务的访问凭据暂不可用，其余数据已迁入。原资料库仍保留；请在原设备打开 uPic，等待配置自动同步。")
            status.message = [status.message, note].compactMap { $0 }.joined(separator: "\n")
        }
        return status
    }

    @discardableResult
    private func prepareAccount(_ identifier: String?, expectedGeneration: UUID, accountEpoch: UInt64? = nil,
                                verifyForMirroring: Bool) throws -> Bool {
        try persistence.withSelection { before in
            guard before.generation == expectedGeneration,
                  accountEpoch == nil || accountEpoch == persistence.accountEpoch else { throw LibraryError.accountChanged }
            // A new partition opens locally first; no old account records can be
            // mirrored before its own migration decision has been recorded.
            let changed = try persistence.activateAccount(identifier, verified: false)
            if allowsCloudSync {
                if before.current.accountID == nil, identifier != nil, before.partitions.count == 1 {
                    // An anonymous "no source" decision cannot stand in for the
                    // first signed-in account: that account may have an archive.
                    try persistence.transaction { context, _ in
                        for marker in try context.fetch(FetchDescriptor<NativeMetadata>())
                            where marker.key == Self.migrationCompleteKey || marker.key == Self.migrationReadyKey {
                            context.delete(marker)
                        }
                    }
                }
                legacyMigrationPending = try Self.migrateLegacy(directory: directory, persistence: persistence, vault: legacyVault)
            } else { try Self.requireMigrationReady(directory: directory, persistence: persistence) }
            guard accountEpoch == nil || accountEpoch == persistence.accountEpoch else { throw LibraryError.accountChanged }
            if verifyForMirroring { _ = try persistence.activateAccount(identifier, verified: true, expectedAccountEpoch: accountEpoch) }
            return changed
        }
    }

    /// Reads the current account generation and full library snapshot in a single
    /// persistence transaction (falling back to receipt recovery only when pending
    /// local completion receipts actually exist).
    public func snapshotWithGeneration() throws -> (generation: UUID, snapshot: LibrarySnapshot) {
        try readSnapshot(expectedGeneration: nil)
    }

    public func snapshot(expectedGeneration: UUID? = nil) throws -> LibrarySnapshot {
        try readSnapshot(expectedGeneration: expectedGeneration).snapshot
    }

    private enum SnapshotReadOutcome {
        case ready(generation: UUID, snapshot: LibrarySnapshot, thumbnailID: UUID, obsoleteNames: Set<String>)
        case needsRecovery(generation: UUID, receipts: [(UploadRecord, Data?)])
    }

    private func readSnapshot(expectedGeneration: UUID?) throws -> (generation: UUID, snapshot: LibrarySnapshot) {
        let outcome: SnapshotReadOutcome = try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            let pendingReceiptRows = try context.fetch(FetchDescriptor<NativeJob>(predicate: #Predicate { $0.completionRecord != nil }))
            if !pendingReceiptRows.isEmpty {
                let receipts = try pendingReceiptRows.map { (try Self.decode(UploadRecord.self, $0.completionRecord), $0.completionThumbnail) }
                return .needsRecovery(generation: selection.generation, receipts: receipts)
            }
            var preferences = try Self.preferences(context)
            let destinations = try Self.destinations(context).filter { $0.deletedAt == nil }.sorted { $0.createdAt < $1.createdAt }
            let rows = try context.fetch(FetchDescriptor<NativeRecord>())
            let (values, obsoleteFromRows) = try Self.resolveRecordsWithObsoleteThumbnails(rows)
            let budgetResult = try Self.enforceBudget(context, rows: rows, records: values,
                                                      thumbnailBudgetBytes: preferences.thumbnailBudgetBytes)
            let records = (budgetResult.purged ? try Self.records(context) : values)
                .filter { $0.deletedAt == nil }
                .sorted { $0.createdAt > $1.createdAt }
            let jobRows = try context.fetch(FetchDescriptor<NativeJob>())
            var jobs: [UploadJob] = try jobRows.map { try Self.decode(UploadJob.self, $0.value) }
            jobs.sort { lhs, rhs in
                if lhs.createdAt == rhs.createdAt { return lhs.position < rhs.position }
                return lhs.createdAt < rhs.createdAt
            }
            if let id = preferences.defaultDestinationID, !destinations.contains(where: { $0.id == id }) { preferences.defaultDestinationID = nil }
            let snapshot = LibrarySnapshot(destinations: destinations, records: records, jobs: jobs, preferences: preferences)
            return .ready(generation: selection.generation, snapshot: snapshot,
                          thumbnailID: selection.current.thumbnailID,
                          obsoleteNames: obsoleteFromRows.union(budgetResult.purgedNames))
        }
        switch outcome {
        case .needsRecovery(let generation, let receipts):
            try publishCompletedReceipts(receipts, expectedGeneration: generation)
            return try readSnapshot(expectedGeneration: generation)
        case .ready(let generation, let snapshot, let thumbnailID, let obsoleteNames):
            try removeObsoleteThumbnailFiles(obsoleteNames, thumbnailID: thumbnailID)
            return (generation: generation, snapshot: snapshot)
        }
    }

    /// Targeted read of all local upload jobs without decoding history records or destinations.
    public func jobs(expectedGeneration: UUID) throws -> [UploadJob] {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            let jobRows = try context.fetch(FetchDescriptor<NativeJob>())
            var jobs: [UploadJob] = try jobRows.map { try Self.decode(UploadJob.self, $0.value) }
            jobs.sort { lhs, rhs in
                if lhs.createdAt == rhs.createdAt { return lhs.position < rhs.position }
                return lhs.createdAt < rhs.createdAt
            }
            return jobs
        }
    }

    /// Targeted read of a single local upload job by ID.
    public func job(id: UUID, expectedGeneration: UUID) throws -> UploadJob? {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            guard let row = try Self.jobRow(context, id: id) else { return nil }
            return try Self.decode(UploadJob.self, row.value)
        }
    }

    /// Targeted read of a single active (non-deleted) destination by ID.
    public func destination(id: UUID, expectedGeneration: UUID) throws -> Destination? {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            let rows = try Self.destinationRows(context, id: id)
            guard let resolved = try Self.resolveDestinations(rows).first, resolved.deletedAt == nil else { return nil }
            return resolved
        }
    }

    /// Single-row progress update that validates attempt identity, non-terminal state,
    /// and monotonic progress without decoding unrelated jobs or history records.
    public func updateJobProgress(id: UUID, progress: Double, expectedGeneration: UUID,
                                  expectedAttemptID: UUID) throws {
        guard progress.isFinite else { return }
        let clamped = min(max(progress, 0), 1)
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            guard let row = try Self.jobRow(context, id: id) else { return }
            var job = try Self.decode(UploadJob.self, row.value)
            guard !job.state.isTerminal,
                  job.executionAttemptID == expectedAttemptID,
                  clamped > job.progress else { return }
            job.progress = clamped
            job.updatedAt = .now
            row.value = try Self.encode(job)
        }
    }

    /// Compatibility upsert for existing programmatic callers. Editors must use
    /// the explicit-intent overload to prevent replacing a newer configuration.
    public func saveDestination(_ destination: Destination, expectedGeneration: UUID? = nil) throws {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            let rows = try Self.destinationRows(context, id: destination.id)
            let existing = try Self.resolveDestinations(rows).first
            guard existing?.deletedAt == nil else { throw LibraryError.destinationDeleted }
            var value = destination
            value.updatedAt = Self.nextDate(existing?.updatedAt); value.revision = UUID()
            try Self.putDestination(value, rows: rows, context: context)
        }
    }

    /// Check the editor's baseline and save under the same local transaction lock.
    /// The lock covers cooperating App/extension writers, not CloudKit mirroring
    /// imports or changes on other devices that have not reached this store yet.
    @discardableResult
    public func saveDestination(_ destination: Destination, intent: DestinationSaveIntent,
                                expectedGeneration: UUID) throws -> Destination {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            let rows = try Self.destinationRows(context, id: destination.id)
            let existing = try Self.resolveDestinations(rows).first
            guard destination.deletedAt == nil, existing?.deletedAt == nil else {
                throw LibraryError.destinationDeleted
            }
            switch intent {
            case .create:
                guard rows.isEmpty else { throw LibraryError.destinationAlreadyExists }
            case .update(let expectedRevision):
                guard let existing else { throw LibraryError.destinationNotFound }
                guard existing.revision == expectedRevision else { throw LibraryError.destinationConflict }
            }
            var value = destination
            value.createdAt = existing?.createdAt ?? value.createdAt
            value.updatedAt = Self.nextDate(existing?.updatedAt)
            value.revision = UUID()
            try Self.putDestination(value, rows: rows, context: context)
            return value
        }
    }

    public func deleteDestination(id: UUID, expectedGeneration: UUID? = nil) throws {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            let rows = try Self.destinationRows(context, id: id)
            guard var value = try Self.resolveDestinations(rows).first else { return }
            value.updatedAt = Self.nextDate(value.updatedAt); value.deletedAt = value.updatedAt; value.revision = UUID()
            try Self.putDestination(value, rows: rows, context: context)
            var preferences = try Self.preferences(context)
            if preferences.defaultDestinationID == id {
                preferences.defaultDestinationID = try Self.destinations(context)
                    .filter { $0.id != id && $0.deletedAt == nil }
                    .min { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }?.id
                preferences.updatedAt = Self.nextDate(preferences.updatedAt)
                try Self.putPreferences(preferences, context: context)
            }
        }
    }

    public func saveRecord(_ record: UploadRecord, expectedGeneration: UUID? = nil) throws {
        if let name = record.thumbnailName { try Self.validateFileName(name) }
        let (thumbnailID, obsoleteNames): (UUID, Set<String>) = try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            var value = record
            let previous = try Self.resolveRecords(Self.recordRows(context, id: record.id)).first
            value.updatedAt = Self.nextDate(previous?.updatedAt)
            let bytes = try value.thumbnailName.flatMap { name -> Data? in
                let url = self.cacheURL(name: name, selection: selection)
                return FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            }
            try Self.putRecord(value, thumbnail: bytes, context: context)
            let budget = try Self.enforceBudget(context)
            var obsolete = budget.purgedNames
            if value.deletedAt != nil || value.thumbnailPurgedAt != nil
                || previous?.deletedAt != nil || previous?.thumbnailPurgedAt != nil {
                obsolete.insert("\(value.id.uuidString.lowercased()).thumbnail")
                if let name = record.thumbnailName { obsolete.insert(name) }
                if let name = previous?.thumbnailName { obsolete.insert(name) }
            }
            return (selection.current.thumbnailID, obsolete)
        }
        try removeObsoleteThumbnailFiles(obsoleteNames, thumbnailID: thumbnailID, forceCheck: true)
    }

    public func deleteRecord(id: UUID, expectedGeneration: UUID? = nil) throws {
        try deleteRecords(ids: [id], expectedGeneration: expectedGeneration)
    }

    /// Commit all selected tombstones together, including any duplicate CloudKit rows.
    public func deleteRecords(ids: Set<UUID>, expectedGeneration: UUID? = nil) throws {
        guard !ids.isEmpty else { return }
        let (thumbnailID, obsoleteNames) = try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            // Bound the SQL IN list even when "Select All" spans the entire library.
            let requested = ids.map(Optional.some)
            let batchSize = 500
            var obsolete = Set<String>()
            for start in stride(from: 0, to: requested.count, by: batchSize) {
                let batch = Array(requested[start...].prefix(batchSize))
                var fetch = FetchDescriptor<NativeRecord>(predicate: #Predicate { batch.contains($0.id) })
                fetch.includePendingChanges = false
                let rows = try context.fetch(fetch)
                let groups = Dictionary(grouping: rows, by: \.id)
                let (records, names) = try Self.resolveRecordsWithObsoleteThumbnails(rows, purgingAll: true)
                obsolete.formUnion(names)
                for var value in records {
                    guard let group = groups[value.id] else { throw LibraryError.unreadableLibrary }
                    value.updatedAt = Self.nextDate(value.updatedAt)
                    value.deletedAt = Self.maxDate(value.deletedAt, value.updatedAt)
                    value.thumbnailPurgedAt = Self.maxDate(value.thumbnailPurgedAt, value.updatedAt)
                    value.thumbnailName = nil
                    try Self.writeRecord(value, to: group, thumbnail: nil)
                }
            }
            return (selection.current.thumbnailID, obsolete)
        }
        try removeObsoleteThumbnailFiles(obsoleteNames, thumbnailID: thumbnailID, forceCheck: true)
    }

    public func saveJob(_ job: UploadJob, expectedGeneration: UUID? = nil) throws {
        try Self.validateFileName(job.stagedFileName)
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in try Self.putJob(job, context: context) }
    }

    /// A new upload must validate its captured destination in the same local
    /// transaction that admits the batch. A second read before this transaction
    /// would still race another app/extension writer during file preparation.
    public func saveJobs(_ jobs: [UploadJob], expectedGeneration: UUID,
                         requiringDestination destination: Destination? = nil) throws {
        for job in jobs { try Self.validateFileName(job.stagedFileName) }
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            if let destination {
                let current = try Self.resolveDestinations(Self.destinationRows(context, id: destination.id)).first
                guard let current, current.deletedAt == nil, current.revision == destination.revision,
                      jobs.allSatisfy({ $0.destination.id == destination.id && $0.destination.revision == destination.revision }) else {
                    throw UPicError.message(L10n.tr("上传目标已更改，请重新选择后上传。"))
                }
            }
            for job in jobs { try Self.putJob(job, context: context) }
        }
    }

    public func updateExistingJob(_ job: UploadJob, expectedGeneration: UUID, expectedStates: Set<UploadState>,
                                  expectedAttemptID: UUID? = nil) throws -> Bool {
        try Self.validateFileName(job.stagedFileName)
        return try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            guard let row = try Self.jobRow(context, id: job.id) else { return false }
            let current = try Self.decode(UploadJob.self, row.value)
            guard expectedStates.contains(current.state),
                  expectedAttemptID == nil || current.executionAttemptID == expectedAttemptID else { return false }
            row.value = try Self.encode(job); return true
        }
    }

    /// First commit a durable local outcome together with success. Publication into the
    /// separately mirrored history is idempotent and recovered after interruption. No
    /// cross-store atomicity is assumed, and cancellation cannot win after this CAS.
    public func completeUpload(_ job: UploadJob, record: UploadRecord, thumbnailData: Data? = nil,
                               expectedGeneration: UUID) throws -> Bool {
        try Self.validateFileName(job.stagedFileName)
        if let name = record.thumbnailName { try Self.validateFileName(name) }
        if let thumbnailData, thumbnailData.count > Self.maximumThumbnailBytes { throw LibraryError.invalidThumbnail }
        guard job.id == record.id, job.state == .succeeded else { return false }
        let completed = try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            guard let row = try Self.jobRow(context, id: job.id),
                  try Self.decode(UploadJob.self, row.value).state == .finishing else { return false }
            var value = record
            if thumbnailData != nil { value.thumbnailName = "\(record.id.uuidString.lowercased()).thumbnail" }
            row.value = try Self.encode(job); row.completionRecord = try Self.encode(value)
            row.completionThumbnail = thumbnailData
            return true
        }
        if completed {
            // A history-store failure must not turn a completed remote upload into a retry.
            // snapshot() retries publication from the durable local outcome.
            try? recoverCompletedUploads(expectedGeneration: expectedGeneration)
        }
        return completed
    }

    public func deleteJob(id: UUID, expectedGeneration: UUID) throws {
        try recoverCompletedUploads(expectedGeneration: expectedGeneration)
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            if let row = try Self.jobRow(context, id: id) { context.delete(row) }
        }
    }

    public func savePreferences(_ preferences: AppPreferences, expectedGeneration: UUID? = nil) throws {
        let (thumbnailID, obsoleteNames): (UUID, Set<String>) = try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            var value = preferences
            value.updatedAt = Self.nextDate(try Self.preferences(context).updatedAt)
            value.thumbnailBudgetBytes = max(0, value.thumbnailBudgetBytes)
            try Self.putPreferences(value, context: context)
            let rows = try context.fetch(FetchDescriptor<NativeRecord>())
            let (records, obsoleteFromRows) = try Self.resolveRecordsWithObsoleteThumbnails(rows)
            let budget = try Self.enforceBudget(context, rows: rows, records: records,
                                                thumbnailBudgetBytes: value.thumbnailBudgetBytes)
            return (selection.current.thumbnailID, obsoleteFromRows.union(budget.purgedNames))
        }
        try removeObsoleteThumbnailFiles(obsoleteNames, thumbnailID: thumbnailID, forceCheck: true)
    }

    public func updatePreferences(changes: [PreferenceChange], expectedGeneration: UUID) throws {
        let cleanup: (UUID, Set<String>)? = try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            var value = try Self.preferences(context)
            let previous = value
            for change in changes {
                switch change {
                case .defaultDestinationID(let id): value.defaultDestinationID = id
                case .defaultDestinationIfUnset(let id):
                    if value.defaultDestinationID == nil { value.defaultDestinationID = id }
                case .outputFormat(let format): value.outputFormat = format
                case .outputTemplate(let template): value.outputTemplate = template
                case .encodeURLPath(let enabled): value.encodeURLPath = enabled
                case .customOutputTemplates(let templates): value.customOutputTemplates = templates
                case .copyAfterUpload(let enabled): value.copyAfterUpload = enabled
                case .thumbnailBudgetBytes(let bytes): value.thumbnailBudgetBytes = max(0, bytes)
                }
            }
            guard value != previous else { return nil }
            value.updatedAt = Self.nextDate(previous.updatedAt)
            try Self.putPreferences(value, context: context)
            let rows = try context.fetch(FetchDescriptor<NativeRecord>())
            let (records, obsoleteFromRows) = try Self.resolveRecordsWithObsoleteThumbnails(rows)
            let budget = try Self.enforceBudget(context, rows: rows, records: records,
                                                thumbnailBudgetBytes: value.thumbnailBudgetBytes)
            return (selection.current.thumbnailID, obsoleteFromRows.union(budget.purgedNames))
        }
        if let (thumbnailID, obsoleteNames) = cleanup {
            try removeObsoleteThumbnailFiles(obsoleteNames, thumbnailID: thumbnailID, forceCheck: true)
        }
    }

    public func writeThumbnail(_ data: Data, for recordID: UUID, expectedGeneration: UUID? = nil) throws -> String {
        guard data.count <= Self.maximumThumbnailBytes else { throw LibraryError.invalidThumbnail }
        let name = "\(recordID.uuidString.lowercased()).thumbnail"
        let thumbnailID: UUID = try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            if let record = try Self.resolveRecords(Self.recordRows(context, id: recordID)).first,
               record.deletedAt != nil || record.thumbnailPurgedAt != nil { throw LibraryError.invalidThumbnail }
            try self.writeCache(data, name: name, selection: selection)
            return selection.current.thumbnailID
        }
        cleanedObsoleteThumbnails[thumbnailID]?.remove(name)
        return name
    }

    public nonisolated func thumbnailURL(named name: String, expectedGeneration: UUID? = nil) throws -> URL {
        try Self.validateFileName(name)
        let selection = try persistence.currentSelectionFast()
        if let expectedGeneration, expectedGeneration != selection.generation { throw LibraryError.accountChanged }
        return cacheURL(name: name, selection: selection)
    }

    /// Returns the existing on-disk cached thumbnail URL if valid (regular non-empty file within
    /// size bounds in the matching account generation) without opening a SwiftData transaction.
    public nonisolated func cachedThumbnailURL(for record: UploadRecord, expectedGeneration: UUID) -> URL? {
        guard record.deletedAt == nil, record.thumbnailPurgedAt == nil, let name = record.thumbnailName else { return nil }
        guard (try? Self.validateFileName(name)) != nil else { return nil }
        guard let selection = try? persistence.currentSelectionFast(), selection.generation == expectedGeneration else { return nil }
        return existingValidCacheURL(name: name, selection: selection)
    }

    public func thumbnailData(for record: UploadRecord, expectedGeneration: UUID) throws -> Data? {
        let fastSelection = try persistence.currentSelectionFast()
        guard fastSelection.generation == expectedGeneration else { throw LibraryError.accountChanged }
        if record.deletedAt == nil, record.thumbnailPurgedAt == nil, let name = record.thumbnailName {
            try Self.validateFileName(name)
            if let url = existingValidCacheURL(name: name, selection: fastSelection),
               let cachedBytes = readCachedRegularFile(at: url) {
                return cachedBytes
            }
        }
        let result: (bytes: Data, name: String, thumbnailID: UUID)? = try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            let rows = try Self.recordRows(context, id: record.id)
            guard let current = try Self.resolveRecords(rows).first, current.deletedAt == nil,
                  current.thumbnailPurgedAt == nil, let name = current.thumbnailName else { return nil }
            try Self.validateFileName(name)
            // Resolve bytes using the same winner as the metadata. A duplicate business
            // identifier from migration must not pair a new record with an older preview.
            var winner: NativeRecord?
            for row in rows {
                let value = try Self.decode(UploadRecord.self, row.value)
                guard value.updatedAt == current.updatedAt, value.url == current.url,
                      value.thumbnailName == current.thumbnailName else { continue }
                if let previous = winner {
                    let previousBytes = try Self.encode(Self.decode(UploadRecord.self, previous.value))
                    let candidateBytes = try Self.encode(value)
                    if previousBytes.lexicographicallyPrecedes(candidateBytes)
                        || (previousBytes == candidateBytes && previous.thumbnail == nil && row.thumbnail != nil) { winner = row }
                } else { winner = row }
            }
            guard let bytes = winner?.thumbnail else { return nil }
            guard bytes.count <= Self.maximumThumbnailBytes else { throw LibraryError.invalidThumbnail }
            if existingValidCacheURL(name: name, selection: selection) == nil {
                try writeCache(bytes, name: name, selection: selection)
            }
            return (bytes, name, selection.current.thumbnailID)
        }
        if let result {
            cleanedObsoleteThumbnails[result.thumbnailID]?.remove(result.name)
            return result.bytes
        }
        return nil
    }

    public func clearLocalThumbnailCache(expectedGeneration: UUID) throws {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, selection in
            let records = try Self.records(context)
            let safeNames = Set(records.compactMap(\.thumbnailName))
            for url in try localThumbnailFiles(selection: selection) where safeNames.contains(url.lastPathComponent) {
                // NativeRecord.thumbnail retains the durable original; only the derived cache is removed.
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    public func localThumbnailCacheBytes() throws -> Int64 {
        try persistence.withSelection { selection in
            try localThumbnailFiles(selection: selection).reduce(0) { total, url in
                total + Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }
        }
    }

    public func cloudAccountID(expectedGeneration: UUID? = nil) throws -> String? {
        try persistence.withSelection { selection in
            if let expectedGeneration, selection.generation != expectedGeneration { throw LibraryError.accountChanged }
            return selection.current.accountID
        }
    }

    public func accountGeneration(expectedAccountID: String? = nil) throws -> UUID {
        try persistence.withSelection { selection in
            if let expectedAccountID, selection.current.accountID != expectedAccountID { throw LibraryError.accountChanged }
            return selection.generation
        }
    }

    @discardableResult
    public func activateCloudAccount(_ identifier: String) throws -> Bool {
        try prepareAccount(identifier, expectedGeneration: accountGeneration(), verifyForMirroring: false)
    }

    /// Count business IDs, including deleted rows that a repeat import cannot restore.
    public func existingLegacyItemCount(in preview: LegacyImportPreview, expectedGeneration: UUID) throws -> Int {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            var destinations = FetchDescriptor<NativeDestination>()
            destinations.propertiesToFetch = [\.id]
            var records = FetchDescriptor<NativeRecord>()
            records.propertiesToFetch = [\.id]
            let destinationIDs = Set(try context.fetch(destinations).map(\.id))
            let recordIDs = Set(try context.fetch(records).map(\.id))
            return preview.destinations.count { destinationIDs.contains($0.id) }
                + preview.records.count { recordIDs.contains($0.id) }
        }
    }

    func importValues(destinations: [Destination], records: [UploadRecord], expectedGeneration: UUID) throws -> LegacyImportReport {
        try persistence.transaction(expectedGeneration: expectedGeneration) { context, _ in
            var addedDestinations = 0, addedRecords = 0, skipped = 0
            for value in destinations {
                let rows = try Self.destinationRows(context, id: value.id)
                guard rows.isEmpty else { skipped += 1; continue }
                try Self.putDestination(value, rows: rows, context: context)
                if addedDestinations == 0 {
                    var preferences = try Self.preferences(context)
                    if preferences.defaultDestinationID == nil {
                        preferences.defaultDestinationID = value.id
                        preferences.updatedAt = Self.nextDate(preferences.updatedAt)
                        try Self.putPreferences(preferences, context: context)
                    }
                }
                addedDestinations += 1
            }
            for value in records {
                guard try Self.recordRows(context, id: value.id).isEmpty else { skipped += 1; continue }
                try Self.putRecord(value, context: context); addedRecords += 1
            }
            return LegacyImportReport(destinations: addedDestinations, records: addedRecords, skippedExisting: skipped)
        }
    }

    private func recoverCompletedUploads(expectedGeneration: UUID?) throws {
        let generation = try expectedGeneration ?? accountGeneration()
        // A separate local save clears the receipt only after its cloud-backed history save.
        let receipts = try persistence.transaction(expectedGeneration: generation) { context, _ in
            try context.fetch(FetchDescriptor<NativeJob>(predicate: #Predicate { $0.completionRecord != nil }))
                .map { (try Self.decode(UploadRecord.self, $0.completionRecord), $0.completionThumbnail) }
        }
        try publishCompletedReceipts(receipts, expectedGeneration: generation)
    }

    private func publishCompletedReceipts(_ receipts: [(UploadRecord, Data?)], expectedGeneration generation: UUID) throws {
        for (record, thumbnail) in receipts {
            let (thumbnailID, purgedNames): (UUID, Set<String>) = try persistence.transaction(expectedGeneration: generation) { context, selection in
                if try Self.recordRows(context, id: record.id).isEmpty { try Self.putRecord(record, thumbnail: thumbnail, context: context) }
                let budget = try Self.enforceBudget(context)
                return (selection.current.thumbnailID, budget.purgedNames)
            }
            try removeObsoleteThumbnailFiles(purgedNames, thumbnailID: thumbnailID, forceCheck: true)
            try persistence.transaction(expectedGeneration: generation) { context, _ in
                if let job = try Self.jobRow(context, id: record.id) { job.completionRecord = nil; job.completionThumbnail = nil }
            }
        }
    }

    private static func requireMigrationReady(directory: URL, persistence: NativePersistence) throws {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("library.sqlite").path) else { return }
        let ready = try persistence.transaction { context, _ in
            try hasMarker(migrationCompleteKey, context: context) || hasMarker(migrationReadyKey, context: context)
        }
        guard ready else { throw LibraryError.migrationRequiresMainApp }
    }

    private static func hasMarker(_ key: String, context: ModelContext) throws -> Bool {
        try context.fetchCount(FetchDescriptor<NativeMetadata>(predicate: #Predicate { $0.key == key })) > 0
    }
    private static func putMarker(_ key: String, context: ModelContext) throws {
        guard try !hasMarker(key, context: context) else { return }
        let marker = NativeMetadata(); marker.key = key; marker.value = Data([1]); context.insert(marker)
    }
    private static func migrateLegacy(directory: URL, persistence: NativePersistence, vault: CredentialVault?) throws -> Int {
        try migrateLegacy(directory: directory, persistence: persistence) { id in
            guard let vault else { return nil }
            // Missing, locked or unavailable old Keychain entries are recoverable
            // per-target omissions; they must not prevent opening the whole app.
            return try? vault.load(id: id)
        }
    }

    /// Read-only lookup seam for deterministic migration tests. No credentials
    /// are logged or stored separately from the complete destination value.
    static func migrateLegacy(directory: URL, persistence: NativePersistence,
                              loadCredentials: (UUID) throws -> [String: String]?) throws -> Int {
        let before = try persistence.withSelection { $0 }
        let migrated = try persistence.transaction(expectedGeneration: before.generation) { context, _ in
            try hasMarker(migrationCompleteKey, context: context)
        }
        guard !migrated else { return 0 }
        let lookup: (UUID) throws -> [String: String]? = { id in try? loadCredentials(id) }
        let canAdoptIdentity = before.current.accountID == nil && before.partitions.count == 1
        let legacy: LegacyLibraryImport?
        if canAdoptIdentity {
            legacy = try LegacyLibraryReader.read(directory: directory, loadCredentials: lookup)
        } else {
            // Determine ownership without touching credentials of another account.
            let active = try LegacyLibraryReader.read(directory: directory, loadCredentials: { _ in nil })
            if let active, active.accountID == before.current.accountID {
                legacy = try LegacyLibraryReader.read(directory: directory, loadCredentials: lookup)
            } else if let account = before.current.accountID {
                legacy = try LegacyLibraryReader.readAccountArchive(directory: directory, accountID: account, loadCredentials: lookup)
            } else { legacy = nil }
        }
        guard let legacy else {
            // No matching source is a completed decision for this partition.
            // Keeping another account's old SQLite file must not block extensions.
            try persistence.transaction(expectedGeneration: before.generation) { context, _ in
                try putMarker(migrationReadyKey, context: context)
                try putMarker(migrationCompleteKey, context: context)
            }
            return 0
        }
        let generation = try persistence.adoptLegacyIdentity(accountID: legacy.accountID,
            thumbnailID: legacy.localStorageID, expectedGeneration: before.generation)
        let missingDestinations = legacy.missingCurrentDestinationIDs
        let missingJobs = legacy.missingJobIDs
        // Separate stores use idempotent inserts with one captured generation.
        // A crash before the local marker leaves this safe to retry from source.
        let unresolvedDestinations = try persistence.transaction(expectedGeneration: generation) { context, selection in
            guard selection.current.accountID == legacy.accountID else { throw LibraryError.accountChanged }
            for value in legacy.snapshot.destinations where !missingDestinations.contains(value.id) {
                if try destinationRows(context, id: value.id).isEmpty { try putDestination(value, rows: [], context: context) }
            }
            for value in legacy.snapshot.records where try recordRows(context, id: value.id).isEmpty {
                var bytes: Data?
                if let name = value.thumbnailName {
                    try validateFileName(name)
                    let file = directory.appendingPathComponent("Thumbnails/\(legacy.localStorageID.uuidString)/\(name)")
                    if FileManager.default.fileExists(atPath: file.path) { bytes = try Data(contentsOf: file) }
                }
                try putRecord(value, thumbnail: bytes, context: context)
            }
            if try context.fetchCount(FetchDescriptor<NativePreferences>()) == 0 { try putPreferences(legacy.snapshot.preferences, context: context) }
            // An existing native value (including a deletion) takes precedence.
            // Never backfill a partial old target over a value received from iCloud.
            let existing = Set(try destinations(context).map(\.id))
            return missingDestinations.subtracting(existing).count
        }
        return try persistence.transaction(expectedGeneration: generation) { context, selection in
            guard selection.current.accountID == legacy.accountID else { throw LibraryError.accountChanged }
            for value in legacy.snapshot.jobs where !missingJobs.contains(value.id) {
                if try jobRow(context, id: value.id) == nil {
                    try validateFileName(value.stagedFileName); try putJob(value, context: context)
                }
            }
            // A current destination never substitutes for the immutable access
            // configuration captured by an older admitted upload job.
            let existingJobs = Set(try context.fetch(FetchDescriptor<NativeJob>()).compactMap(\.id))
            let unresolved = unresolvedDestinations + missingJobs.subtracting(existingJobs).count
            try putMarker(migrationReadyKey, context: context)
            if unresolved == 0 { try putMarker(migrationCompleteKey, context: context) }
            return unresolved
        }
    }

    private nonisolated func cacheURL(name: String, selection: NativePersistence.Selection) -> URL {
        thumbnailsDirectory.appendingPathComponent(selection.current.thumbnailID.uuidString).appendingPathComponent(name)
    }
    private nonisolated func existingValidCacheURL(name: String, selection: NativePersistence.Selection) -> URL? {
        let root = thumbnailsDirectory.appendingPathComponent(selection.current.thumbnailID.uuidString)
        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let url = root.appendingPathComponent(name)
        var fileInfo = stat()
        guard lstat(url.path, &fileInfo) == 0,
              (fileInfo.st_mode & S_IFMT) == S_IFREG,
              fileInfo.st_size > 0,
              fileInfo.st_size <= Self.maximumThumbnailBytes else { return nil }
        return url
    }
    private nonisolated func readCachedRegularFile(at url: URL) -> Data? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0,
              (attributes.st_mode & S_IFMT) == S_IFREG,
              attributes.st_size > 0,
              attributes.st_size <= Self.maximumThumbnailBytes else { return nil }
        guard let data = try? handle.read(upToCount: Self.maximumThumbnailBytes + 1),
              !data.isEmpty,
              data.count <= Self.maximumThumbnailBytes else { return nil }
        return data
    }
    private nonisolated func writeCache(_ data: Data, name: String, selection: NativePersistence.Selection) throws {
        let url = cacheURL(name: name, selection: selection)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }
    private nonisolated func localThumbnailFiles(selection: NativePersistence.Selection) throws -> [URL] {
        let root = thumbnailsDirectory.appendingPathComponent(selection.current.thumbnailID.uuidString)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw LibraryError.invalidFileName }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .filter { let info = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]); return info.isRegularFile == true && info.isSymbolicLink != true }
    }
    private func removeObsoleteThumbnailFiles(_ names: Set<String>, thumbnailID: UUID, forceCheck: Bool = false) throws {
        guard !names.isEmpty else { return }
        let candidates = forceCheck ? names : names.subtracting(cleanedObsoleteThumbnails[thumbnailID] ?? [])
        guard !candidates.isEmpty else { return }
        let root = thumbnailsDirectory.appendingPathComponent(thumbnailID.uuidString)
        if FileManager.default.fileExists(atPath: root.path) {
            for name in candidates {
                guard (try? Self.validateFileName(name)) != nil else { continue }
                let url = root.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            }
        }
        cleanedObsoleteThumbnails[thumbnailID, default: []].formUnion(candidates)
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value)
    }
    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) throws -> T {
        guard let data else { throw LibraryError.unreadableLibrary }
        do { return try JSONDecoder().decode(type, from: data) } catch { throw LibraryError.unreadableLibrary }
    }
    private static func nextDate(_ previous: Date?) -> Date { max(.now, (previous ?? .distantPast).addingTimeInterval(0.001)) }
    private static func validateFileName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0") else {
            throw LibraryError.invalidFileName
        }
    }
    private static func destinationRows(_ context: ModelContext, id: UUID) throws -> [NativeDestination] {
        try context.fetch(FetchDescriptor<NativeDestination>(predicate: #Predicate { $0.id == id }))
    }
    private static func recordRows(_ context: ModelContext, id: UUID) throws -> [NativeRecord] {
        try context.fetch(FetchDescriptor<NativeRecord>(predicate: #Predicate { $0.id == id }))
    }
    private static func jobRow(_ context: ModelContext, id: UUID) throws -> NativeJob? {
        try context.fetch(FetchDescriptor<NativeJob>(predicate: #Predicate { $0.id == id })).first
    }
    private static func destinations(_ context: ModelContext) throws -> [Destination] { try resolveDestinations(context.fetch(FetchDescriptor<NativeDestination>())) }
    private static func records(_ context: ModelContext) throws -> [UploadRecord] { try resolveRecords(context.fetch(FetchDescriptor<NativeRecord>())) }

    /// CloudKit does not provide global unique constraints. Existing business UUIDs are
    /// resolved deterministically after two devices independently migrate the same source.
    private static func resolveDestinations(_ rows: [NativeDestination]) throws -> [Destination] {
        var values: [UUID: Destination] = [:]
        for row in rows {
            var value = try decode(Destination.self, row.value)
            guard row.id == value.id else { throw LibraryError.unreadableLibrary }
            value.deletedAt = maxDate(value.deletedAt, row.deletedAt)
            if let existing = values[value.id] {
                let deletion = maxDate(existing.deletedAt, value.deletedAt)
                value = try preferred(existing, value, dates: (existing.updatedAt, value.updatedAt))
                value.deletedAt = deletion
            }
            values[value.id] = value
        }
        return Array(values.values)
    }
    private static func resolveRecords(_ rows: [NativeRecord]) throws -> [UploadRecord] {
        try resolveRecordsWithObsoleteThumbnails(rows).records
    }
    private static func resolveRecordsWithObsoleteThumbnails(
        _ rows: [NativeRecord], purgingAll: Bool = false
    ) throws -> (records: [UploadRecord], obsoleteThumbnailNames: Set<String>) {
        var values: [UUID: UploadRecord] = [:]
        var rawThumbnailNames: [UUID: [String]] = [:]
        for row in rows {
            var value = try decode(UploadRecord.self, row.value)
            guard row.id == value.id else { throw LibraryError.unreadableLibrary }
            if let name = value.thumbnailName {
                rawThumbnailNames[value.id, default: []].append(name)
            }
            value.deletedAt = maxDate(value.deletedAt, row.deletedAt)
            value.thumbnailPurgedAt = maxDate(value.thumbnailPurgedAt, row.thumbnailPurgedAt)
            if let existing = values[value.id] {
                let deletion = maxDate(existing.deletedAt, value.deletedAt), purge = maxDate(existing.thumbnailPurgedAt, value.thumbnailPurgedAt)
                value = try preferred(existing, value, dates: (existing.updatedAt, value.updatedAt))
                value.deletedAt = deletion; value.thumbnailPurgedAt = purge
            }
            if value.deletedAt != nil || value.thumbnailPurgedAt != nil { value.thumbnailName = nil }
            values[value.id] = value
        }
        var obsolete: Set<String> = []
        for (id, value) in values where purgingAll || value.deletedAt != nil || value.thumbnailPurgedAt != nil {
            obsolete.insert("\(id.uuidString.lowercased()).thumbnail")
            for name in rawThumbnailNames[id] ?? [] {
                obsolete.insert(name)
            }
        }
        return (Array(values.values), obsolete)
    }
    private static func preferred<T: Encodable>(_ lhs: T, _ rhs: T, dates: (Date, Date)) throws -> T {
        if dates.0 != dates.1 { return dates.0 > dates.1 ? lhs : rhs }
        return try encode(lhs).lexicographicallyPrecedes(encode(rhs)) ? rhs : lhs
    }
    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        if let lhs, let rhs { return max(lhs, rhs) }; return lhs ?? rhs
    }
    private static func preferences(_ context: ModelContext) throws -> AppPreferences {
        var result = AppPreferences(updatedAt: .distantPast)
        for row in try context.fetch(FetchDescriptor<NativePreferences>()) {
            let value = try decode(AppPreferences.self, row.value)
            result = try preferred(result, value, dates: (result.updatedAt, value.updatedAt))
        }
        return result
    }
    private static func putDestination(_ value: Destination, rows: [NativeDestination], context: ModelContext) throws {
        let bytes = try encode(value)
        let targets: [NativeDestination]
        if rows.isEmpty { let row = NativeDestination(); context.insert(row); targets = [row] } else { targets = rows }
        for row in targets { row.id = value.id; row.value = bytes; if let deleted = value.deletedAt { row.deletedAt = deleted } }
    }
    private static func putRecord(_ incoming: UploadRecord, thumbnail: Data? = nil, context: ModelContext) throws {
        var value = incoming
        if let name = value.thumbnailName { try validateFileName(name) }
        let rows = try recordRows(context, id: value.id)
        if let existing = try resolveRecords(rows).first {
            value.deletedAt = maxDate(value.deletedAt, existing.deletedAt)
            value.thumbnailPurgedAt = maxDate(value.thumbnailPurgedAt, existing.thumbnailPurgedAt)
        }
        if value.deletedAt != nil || value.thumbnailPurgedAt != nil { value.thumbnailName = nil }
        let targets: [NativeRecord]
        if rows.isEmpty { let row = NativeRecord(); context.insert(row); targets = [row] } else { targets = rows }
        try writeRecord(value, to: targets, thumbnail: thumbnail)
    }
    private static func writeRecord(_ value: UploadRecord, to targets: [NativeRecord], thumbnail: Data?) throws {
        let bytes = try encode(value)
        for row in targets {
            row.id = value.id; row.value = bytes
            if let deleted = value.deletedAt { row.deletedAt = deleted }
            if let purged = value.thumbnailPurgedAt { row.thumbnailPurgedAt = purged }
            if value.thumbnailName == nil { row.thumbnail = nil; row.thumbnailByteCount = 0 }
            else if let thumbnail { row.thumbnail = thumbnail; row.thumbnailByteCount = Int64(thumbnail.count) }
        }
    }
    private static func putJob(_ value: UploadJob, context: ModelContext) throws {
        let row = try jobRow(context, id: value.id) ?? NativeJob()
        if row.modelContext == nil { context.insert(row) }
        row.id = value.id; row.value = try encode(value)
    }
    private static func putPreferences(_ value: AppPreferences, context: ModelContext) throws {
        var rows = try context.fetch(FetchDescriptor<NativePreferences>())
        if rows.isEmpty { let row = NativePreferences(); context.insert(row); rows = [row] }
        let bytes = try encode(value)
        for row in rows { row.key = "preferences"; row.value = bytes }
    }
    @discardableResult
    private static func enforceBudget(_ context: ModelContext, rows suppliedRows: [NativeRecord]? = nil,
                                      records suppliedRecords: [UploadRecord]? = nil,
                                      thumbnailBudgetBytes suppliedBudget: Int64? = nil) throws -> (purged: Bool, purgedNames: Set<String>) {
        let budget = max(0, try suppliedBudget ?? preferences(context).thumbnailBudgetBytes)
        let rows = try suppliedRows ?? context.fetch(FetchDescriptor<NativeRecord>())
        // This path also runs on UI reads after system imports. Size metadata
        // avoids faulting every external image blob just to check the budget.
        let sizes = Dictionary(grouping: rows, by: \.id).mapValues { max(0, $0.compactMap(\.thumbnailByteCount).max() ?? 0) }
        let records = try (suppliedRecords ?? resolveRecords(rows)).filter { $0.deletedAt == nil && $0.thumbnailPurgedAt == nil && $0.thumbnailName != nil }
        var purged = false
        var purgedNames: Set<String> = []
        var total = records.reduce(Int64(0)) { $0 + (sizes[$1.id] ?? 0) }
        guard total > budget else { return (false, []) }
        for var record in records.sorted(by: { $0.createdAt < $1.createdAt }) where total > budget {
            let size = sizes[record.id] ?? 0
            guard size > 0 else { continue }
            if let name = record.thumbnailName { purgedNames.insert(name) }
            purgedNames.insert("\(record.id.uuidString.lowercased()).thumbnail")
            record.thumbnailName = nil; record.thumbnailPurgedAt = .now; record.updatedAt = nextDate(record.updatedAt)
            try putRecord(record, context: context); total -= size; purged = true
        }
        return (purged, purgedNames)
    }
}
