import UPicLocalization
import CoreFoundation
import Foundation
import Darwin
import UPicDomain

public struct PluginUpdateOffer: Codable, Equatable, Sendable {
    public var id: String
    public var version: String
    public var packageURL: String
    public var sha256: String
    public var minHostVersion: String?
    public init(id: String, version: String, packageURL: String, sha256: String, minHostVersion: String? = nil) {
        self.minHostVersion = minHostVersion
        self.id = id; self.version = version; self.packageURL = packageURL; self.sha256 = sha256
    }
}

/// Explicit device-local authorization pinning one plugin's trusted HTTPS update URL.
public struct PluginUpdateSource: Codable, Equatable, Sendable {
    public var pluginID: String
    public var indexURL: String
    public init(pluginID: String, indexURL: String) {
        self.pluginID = pluginID; self.indexURL = indexURL
    }
}

public enum PluginAutomaticUpdateOutcome: Equatable, Sendable {
    case upToDate
    case installed(PluginPackage)
    case approvalRequired(PluginPackage)
    case available(PluginUpdateOffer)
}

/// A package-local failure, suitable for display without raw paths or NSError
/// diagnostics. An unreadable bundled manifest may have only a bundle name.
public struct PluginCatalogIssue: Equatable, Sendable, Identifiable {
    public enum Origin: String, Sendable { case installed, bundled, selection }
    public let pluginID: String?
    public let version: String?
    public let origin: Origin
    public let bundleName: String?
    public let reason: PluginFailure
    public var id: String { "\(origin.rawValue):\(pluginID ?? bundleName ?? "unknown")@\(version ?? "")" }
    public var message: String { reason.localizedDescription }

    public init(pluginID: String?, version: String?, origin: Origin = .installed,
                bundleName: String? = nil, error: any Error) {
        self.pluginID = pluginID; self.version = version; self.origin = origin; self.bundleName = bundleName
        self.reason = error as? PluginFailure ?? .invalidPackage(L10n.tr("无法读取插件包，请重新安装该版本。"))
    }
}

/// Inventory is diagnostic only. Presence here never grants execution trust;
/// selected packages and queued jobs still pass the complete execution gate.
public struct PluginCatalogInventory: Equatable, Sendable {
    public var packages: [PluginPackage]
    public var issues: [PluginCatalogIssue]
}

/// Complete UI-facing snapshot resolved under a single cross-process catalog lock.
public struct PluginCatalogOverview: Equatable, Sendable {
    public var current: [PluginPackage]
    public var pending: [PluginPackage]
    public var disabled: [PluginPackage]
    public var installedVersions: [String: [PluginPackage]]
    public var untrustedIDs: Set<String>
    public var issues: [PluginCatalogIssue]
    public var trustedVersionKeys: Set<String>
    public var automaticUpdatesEnabledIDs: Set<String>
    public var updateSources: [String: PluginUpdateSource]

    public init(
        current: [PluginPackage],
        pending: [PluginPackage],
        disabled: [PluginPackage],
        installedVersions: [String: [PluginPackage]],
        untrustedIDs: Set<String>,
        issues: [PluginCatalogIssue],
        trustedVersionKeys: Set<String> = [],
        automaticUpdatesEnabledIDs: Set<String> = [],
        updateSources: [String: PluginUpdateSource] = [:]
    ) {
        self.current = current
        self.pending = pending
        self.disabled = disabled
        self.installedVersions = installedVersions
        self.untrustedIDs = untrustedIDs
        self.issues = issues
        self.trustedVersionKeys = trustedVersionKeys
        self.automaticUpdatesEnabledIDs = automaticUpdatesEnabledIDs
        self.updateSources = updateSources
    }
}

/// Lightweight lock-free metadata stamp of `catalog.json` used by foreground
/// polling to avoid taking cross-process file locks when nothing changed.
public struct PluginCatalogFingerprint: Equatable, Sendable {
    let exists: Bool
    let inode: UInt64
    let size: Int64
    let mtimeSec: Int
    let mtimeNsec: Int
}

/// Store packages and trust in a device-local App Group directory. Every read
/// refreshes under the same cross-process lock used by installs and trust edits.
public actor PluginCatalog {
    private struct Installed: Codable, Equatable {
        var id: String; var version: String; var digest: String; var trusted: Bool
        var bundled: Bool?
        var sourceURL: String?
    }
    private struct State: Codable, Equatable {
        var packages: [Installed] = []
        var automaticUpdates: [String: Bool] = [:]
        var updateSources: [String: PluginUpdateSource]?
        var revokedUpdateSources: Set<String>?
        // Optional for catalogs written before lifecycle controls existed.
        var selectedVersions: [String: String]?
        var disabledPlugins: Set<String>?
        // Keep the immutable identity after discarding the files. A manual
        // reinstall may restore identical bytes, but automatic checks skip them.
        var discardedDigests: [String: String]?
    }
    private struct ParentDirStamp: Equatable, Sendable {
        let path: String
        let dev: Int32
        let inode: UInt64
    }
    private struct EntryStamp: Equatable, Sendable {
        let relativePath: String
        let dev: Int32
        let inode: UInt64
        let mode: UInt16
        let size: Int64
        let nlink: UInt16
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
    }
    private struct CacheKey: Hashable, Sendable {
        let id: String
        let version: String
        let digest: String
    }
    private struct CachedPackage: Sendable {
        let manifest: PluginManifest
        let localizationCatalogs: [String: [String: String]]
        let source: String
        let directory: URL
        let parentStamps: [ParentDirStamp]
        let entryStamps: [EntryStamp]
    }
    private struct VerifiedCache: Sendable {
        var entries: [CacheKey: CachedPackage] = [:]
        var fullReadCount = 0
        var cacheHitCount = 0
    }
    private struct Snapshot {
        let manifest: PluginManifest
        let files: [String: Data]
        let digest: String
        let localizationCatalogs: [String: [String: String]]
        let entryStamps: [EntryStamp]
        var source: String? { files[manifest.entry].flatMap { String(data: $0, encoding: .utf8) } }
    }
    private let root: URL
    private let bootstrapIssues: [PluginCatalogIssue]
    private var verifiedCache: VerifiedCache
    private let changeBroadcaster = CatalogChangeBroadcaster()

    public init(rootDirectory: URL, bundledDirectories: [URL] = []) throws {
        guard rootDirectory.isFileURL else { throw PluginFailure.invalidPackage(L10n.tr("安装目录必须是本地目录")) }
        let root = rootDirectory.standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
        var initialCache = VerifiedCache()
        // Copy trusted App Bundle content now. App updates must not remove the
        // versions pinned by jobs that were queued on a previous app version.
        let (issues, _) = try Self.withStore(root: root) { state in
            var issues: [PluginCatalogIssue] = []
            for directory in bundledDirectories {
                try Task.checkCancellation()
                try FileRuntimeActivity.checkCurrent()
                var manifest: PluginManifest?
                do {
                    let snapshot = try Self.readPackage(directory)
                    manifest = snapshot.manifest
                    // A failed package must not persist a partial trust/source
                    // mutation. Files are immutable and a completed orphan copy
                    // can be recovered by the normal install path later.
                    var candidate = state
                    _ = try Self.install(snapshot, trust: true, bundled: true, root: root, state: &candidate, cache: &initialCache)
                    state = candidate
                } catch let error as PluginFailure {
                    issues.append(PluginCatalogIssue(pluginID: manifest?.id, version: manifest?.version,
                        origin: .bundled, bundleName: directory.lastPathComponent, error: error))
                }
                // Index, locking and package write errors deliberately escape.
            }
            return issues
        }
        bootstrapIssues = issues
        verifiedCache = initialCache
    }

    var fullPackageReadCount: Int { verifiedCache.fullReadCount }
    var verifiedCacheHitCount: Int { verifiedCache.cacheHitCount }

    /// Yields whenever `catalog.json` mutates locally or via a cross-process
    /// `group.svend.uPic.catalogChanged` Darwin notification. Unregisters observers on termination.
    public func catalogChangeEvents() -> AsyncStream<Void> {
        let broadcaster = self.changeBroadcaster
        return AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let cancelInProcess = broadcaster.subscribe {
                continuation.yield(())
            }
            let cancelDarwin = CatalogDarwinNotificationHub.shared.addObserver {
                continuation.yield(())
            }
            continuation.onTermination = { _ in
                cancelInProcess()
                cancelDarwin()
            }
        }
    }

    private func withStore<T>(_ operation: (inout State, inout VerifiedCache) throws -> T) throws -> T {
        var cache = verifiedCache
        let (result, changed) = try Self.withStore(root: root) { state in
            try operation(&state, &cache)
        }
        verifiedCache = cache
        if changed {
            changeBroadcaster.broadcast()
        }
        return result
    }

    public func inventory() throws -> PluginCatalogInventory {
        try withStore { state, cache in
            var result = try Self.inventory(root: root, records: state.packages, cache: &cache)
            result.issues += bootstrapIssues.filter { initial in
                !result.issues.contains { $0.pluginID == initial.pluginID && $0.version == initial.version && $0.reason == initial.reason }
            }
            return result
        }
    }

    /// Lock-free `stat` check of `catalog.json` so periodic foreground polling can
    /// skip acquiring cross-process `flock` locks when the catalog file is unchanged.
    public func catalogFingerprint() -> PluginCatalogFingerprint {
        let stateURL = root.appendingPathComponent("catalog.json")
        var info = stat()
        guard lstat(stateURL.path, &info) == 0 else {
            return PluginCatalogFingerprint(exists: false, inode: 0, size: 0, mtimeSec: 0, mtimeNsec: 0)
        }
        return PluginCatalogFingerprint(
            exists: true,
            inode: info.st_ino,
            size: info.st_size,
            mtimeSec: info.st_mtimespec.tv_sec,
            mtimeNsec: info.st_mtimespec.tv_nsec
        )
    }

    /// Resolve the full plugin inventory, active/disabled/pending selections,
    /// trust status, automatic update flags, trusted update sources, and issues
    /// under a single cross-process catalog lock.
    public func overview() throws -> PluginCatalogOverview {
        try withStore { state, cache in
            var inventory = try Self.inventory(root: root, records: state.packages, cache: &cache)
            inventory.issues += bootstrapIssues.filter { initial in
                !inventory.issues.contains { $0.pluginID == initial.pluginID && $0.version == initial.version && $0.reason == initial.reason }
            }
            let versions = Dictionary(grouping: inventory.packages, by: \.manifest.id)
            var current: [PluginPackage] = []
            var pending: [PluginPackage] = []
            var disabled: [PluginPackage] = []
            var untrusted: Set<String> = []
            var issues = inventory.issues
            let packagesByKey = Dictionary(
                inventory.packages.map { ("\($0.manifest.id)@\($0.manifest.version)", $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let recordsByKey = Dictionary(
                state.packages.map { ("\($0.id)@\($0.version)", $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var trustedVersionKeys: Set<String> = []
            for (key, _) in packagesByKey {
                if recordsByKey[key]?.trusted == true {
                    trustedVersionKeys.insert(key)
                }
            }
            let ids = Set(inventory.packages.map(\.manifest.id) + inventory.issues.compactMap(\.pluginID))
            for id in ids.sorted() {
                try Task.checkCancellation()
                try FileRuntimeActivity.checkCurrent()
                var selectedVersion = state.selectedVersions?[id]
                let isInstalled = state.packages.contains { $0.id == id }
                if !isInstalled {
                    let issue = PluginCatalogIssue(pluginID: id, version: selectedVersion, origin: .selection, error: PluginFailure.notInstalled)
                    if !issues.contains(where: { $0.pluginID == id && $0.reason == issue.reason }) { issues.append(issue) }
                    continue
                }
                if state.disabledPlugins?.contains(id) == true {
                    if let selectedVersion {
                        if let cached = packagesByKey["\(id)@\(selectedVersion)"] {
                            disabled.append(cached)
                        } else {
                            do {
                                let resolved = try Self.resolve(id: id, version: selectedVersion, root: root, state: state, cache: &cache)
                                disabled.append(resolved)
                                let key = "\(resolved.manifest.id)@\(resolved.manifest.version)"
                                if recordsByKey[key]?.trusted == true { trustedVersionKeys.insert(key) }
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                let issue = PluginCatalogIssue(pluginID: id, version: selectedVersion, origin: .selection, error: error)
                                if !issues.contains(where: { $0.pluginID == id && $0.reason == issue.reason }) { issues.append(issue) }
                            }
                        }
                    } else if let first = versions[id]?.first {
                        disabled.append(first)
                    }
                    continue
                }
                do {
                    let selected = try Self.resolve(id: id, version: selectedVersion, root: root, state: state,
                                                    cache: &cache, inventory: packagesByKey)
                    current.append(selected)
                    let key = "\(selected.manifest.id)@\(selected.manifest.version)"
                    if recordsByKey[key]?.trusted == true { trustedVersionKeys.insert(key) }
                    else { untrusted.insert(id) }
                    selectedVersion = selected.manifest.version
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let issue = PluginCatalogIssue(pluginID: id, version: selectedVersion, origin: .selection, error: error)
                    if !issues.contains(where: { $0.pluginID == id && $0.reason == issue.reason }) { issues.append(issue) }
                }
                for candidate in versions[id] ?? [] where candidate.manifest.version != selectedVersion {
                    let key = "\(candidate.manifest.id)@\(candidate.manifest.version)"
                    if let stored = recordsByKey[key] {
                        if !stored.trusted { pending.append(candidate) }
                    } else {
                        issues.append(PluginCatalogIssue(pluginID: id, version: candidate.manifest.version, error: PluginFailure.notInstalled))
                    }
                }
            }
            var automaticUpdatesEnabledIDs: Set<String> = []
            for id in Set(state.packages.map(\.id)) {
                let enabled = state.disabledPlugins?.contains(id) != true &&
                    (state.automaticUpdates[id] ?? state.packages.contains { $0.id == id && $0.bundled == true })
                if enabled { automaticUpdatesEnabledIDs.insert(id) }
            }
            return PluginCatalogOverview(
                current: current,
                pending: pending,
                disabled: disabled,
                installedVersions: versions,
                untrustedIDs: untrusted,
                issues: issues,
                trustedVersionKeys: trustedVersionKeys,
                automaticUpdatesEnabledIDs: automaticUpdatesEnabledIDs,
                updateSources: state.updateSources ?? [:]
            )
        }
    }

    public func list() throws -> [PluginPackage] {
        try inventory().packages
    }

    /// New work uses the explicit local selection, otherwise the newest trusted
    /// package. Disabled plugins reject new work. Version-pinned jobs can still
    /// load retained packages; execution always requires separate current trust.
    public func package(id: String, version: String? = nil) throws -> PluginPackage {
        try withStore { state, cache in
            if version == nil, state.disabledPlugins?.contains(id) == true { throw PluginFailure.disabled }
            return try Self.resolve(id: id, version: version ?? state.selectedVersions?[id], root: root, state: state, cache: &cache)
        }
    }

    /// Resolves the package, verifies on-disk integrity and current execution trust,
    /// and returns both the package and UTF-8 JavaScript source under a single catalog lock.
    public func authorizedPackage(id: String, version: String? = nil) throws -> (package: PluginPackage, source: String) {
        try withStore { state, cache in
            if version == nil, state.disabledPlugins?.contains(id) == true { throw PluginFailure.disabled }
            let targetVersion = version ?? state.selectedVersions?[id]
            return try Self.withCompatibleRecord(id: id, version: targetVersion, state: state) { installed in
                let resolved = try Self.loadInstalled(installed, root: root, cache: &cache)
                guard installed.trusted else { throw PluginFailure.untrusted }
                return resolved
            }
        }
    }

    public func listInstalledVersions(for id: String) throws -> [PluginPackage] {
        try withStore { state, cache in
            try Self.inventory(root: root, records: state.packages.filter { $0.id == id }, cache: &cache).packages
        }
    }

    public func isEnabled(for id: String) throws -> Bool {
        try withStore { state, _ in
            guard state.packages.contains(where: { $0.id == id }) else { throw PluginFailure.notInstalled }
            return state.disabledPlugins?.contains(id) != true
        }
    }

    /// Logical removal only: immutable versions and trust stay available to
    /// already admitted jobs. Re-enabling never silently re-enables updates.
    public func setEnabled(_ enabled: Bool, for id: String) throws {
        try withStore { state, _ in
            guard state.packages.contains(where: { $0.id == id }) else { throw PluginFailure.notInstalled }
            if state.disabledPlugins == nil { state.disabledPlugins = [] }
            if enabled { state.disabledPlugins?.remove(id) }
            else { state.disabledPlugins?.insert(id); state.automaticUpdates[id] = false }
        }
    }

    /// A manual choice is stable across installs, app restarts and another
    /// process checking updates. Only reviewed, unchanged packages can be chosen.
    @discardableResult public func setSelectedVersion(for id: String, version: String) throws -> PluginPackage {
        try withStore { state, cache in
            let package = try Self.resolve(id: id, version: version, root: root, state: state, cache: &cache)
            guard Self.record(package, state: state)?.trusted == true else { throw PluginFailure.untrusted }
            if state.selectedVersions == nil { state.selectedVersions = [:] }
            state.selectedVersions?[id] = version
            state.automaticUpdates[id] = false
            return package
        }
    }

    public func selectedVersion(for id: String) throws -> String? {
        try withStore { state, _ in state.selectedVersions?[id] }
    }

    /// Also call before replaying a prepared native request: loading a saved
    /// checkpoint must not bypass a later execution-trust revocation.
    public func requireExecutionAuthorization(for plugin: PluginPackage) throws {
        try withStore { state, cache in
            _ = try Self.verifiedEntry(plugin, root: root, state: state, cache: &cache)
            guard Self.record(plugin, state: state)?.trusted == true else { throw PluginFailure.untrusted }
        }
    }

    public func isTrusted(_ plugin: PluginPackage) throws -> Bool {
        try withStore { state, cache in
            _ = try Self.verifiedEntry(plugin, root: root, state: state, cache: &cache)
            return Self.record(plugin, state: state)?.trusted == true
        }
    }

    /// Call after the local user has reviewed this exact installed package.
    public func setTrusted(_ plugin: PluginPackage, trusted: Bool) throws {
        try withStore { state, cache in
            _ = try Self.verifiedEntry(plugin, root: root, state: state, cache: &cache)
            let previous = try Self.previousTrustedManifest(id: plugin.manifest.id, root: root, state: &state, cache: &cache)
            guard let index = state.packages.firstIndex(where: { $0.id == plugin.manifest.id && $0.version == plugin.manifest.version }) else { throw PluginFailure.notInstalled }
            state.packages[index].trusted = trusted
            try Self.reconcileUpdateSource(id: plugin.manifest.id, previous: previous, root: root, state: &state, cache: &cache)
        }
    }

    /// Only a pending third-party version can be discarded. Recheck trust
    /// under the catalog lock in case another window approved it after review.
    public func removeUntrustedOrStaged(id: String, version: String, jobs: [UploadJob] = []) throws {
        guard !jobs.contains(where: { !$0.state.isTerminal && $0.destination.pluginID == id && $0.pluginVersion == version }) else {
            throw PluginFailure.invalidPackage(L10n.tr("仍有上传任务正在使用此插件版本。"))
        }
        try withStore { state, cache in
            guard let index = state.packages.firstIndex(where: { $0.id == id && $0.version == version }) else {
                throw PluginFailure.notInstalled
            }
            let record = state.packages[index]
            guard !record.trusted, record.bundled != true else {
                throw PluginFailure.invalidPackage(L10n.tr("只能移除待确认的第三方插件版本。"))
            }
            state.packages.remove(at: index)
            if state.discardedDigests == nil { state.discardedDigests = [:] }
            state.discardedDigests?["\(id)@\(version)"] = record.digest
            cache.entries.removeValue(forKey: CacheKey(id: id, version: version, digest: record.digest))
            if state.selectedVersions?[id] == version { state.selectedVersions?.removeValue(forKey: id) }
            if !state.packages.contains(where: { $0.id == id }) {
                state.disabledPlugins?.remove(id)
                state.automaticUpdates.removeValue(forKey: id)
                state.updateSources?.removeValue(forKey: id)
            }
        }
    }

    public func automaticUpdatesEnabled(for id: String) throws -> Bool {
        try withStore { state, _ in
            state.disabledPlugins?.contains(id) != true &&
                (state.automaticUpdates[id] ?? state.packages.contains { $0.id == id && $0.bundled == true })
        }
    }
    public func setAutomaticUpdates(for id: String, enabled: Bool) throws {
        try withStore { state, cache in
            _ = try Self.resolve(id: id, version: nil, root: root, state: state, cache: &cache)
            if enabled {
                guard state.disabledPlugins?.contains(id) != true else { throw PluginFailure.disabled }
                // Explicitly opting back in ends a manual version hold.
                state.selectedVersions?.removeValue(forKey: id)
            }
            state.automaticUpdates[id] = enabled
        }
    }

    /// Security/compatibility boundary for third-party or general plugin upgrades.
    /// Adding optional non-secret, non-endpoint configuration fields or updating options/copy
    /// on non-endpoint fields stays eligible for silent automatic updates, whereas changing
    /// credentials, network hosts/endpoints, endpoint templates, capabilities, or update source
    /// requires explicit user approval.
    public static func requiresUpgradeApproval(from old: PluginManifest, to new: PluginManifest) -> Bool {
        old.id != new.id || old.publisher != new.publisher || old.updateURL != new.updateURL ||
        !fieldsAreUpgradeCompatible(from: old.fields, to: new.fields, endpointFields: Set(old.endpointFields).union(new.endpointFields)) ||
        !composerIsUpgradeCompatible(from: old.endpointComposer, to: new.endpointComposer) ||
        !presetsAreUpgradeCompatible(from: old.presets, to: new.presets, fields: new.fields, endpointFields: Set(old.endpointFields).union(new.endpointFields)) ||
        old.effectiveFileSaveCapability != new.effectiveFileSaveCapability ||
        !Set(new.requiredCapabilities ?? []).isSubset(of: Set(old.requiredCapabilities ?? [])) ||
        !Set(new.allowedHosts).isSubset(of: Set(old.allowedHosts)) ||
        !Set(new.endpointFields).isSubset(of: Set(old.endpointFields))
    }

    /// Streamlined security boundary for official bundled plugins receiving verified updates
    /// from their original official update source: routine fixes, new configuration fields,
    /// presets, and host-supported capabilities auto-update silently, while host/endpoint
    /// escalation, publisher/updateURL changes, or secret credential changes still require review.
    public static func requiresOfficialBundledUpgradeApproval(from old: PluginManifest, to new: PluginManifest) -> Bool {
        old.id != new.id || old.publisher != new.publisher || old.updateURL != new.updateURL ||
        !secretFieldsAreUpgradeCompatible(from: old.fields, to: new.fields) ||
        !Set(new.allowedHosts).isSubset(of: Set(old.allowedHosts)) ||
        !Set(new.endpointFields).isSubset(of: Set(old.endpointFields))
    }

    private static func secretFieldsAreUpgradeCompatible(from old: [PluginField], to new: [PluginField]) -> Bool {
        let oldSecrets = old.filter { $0.type == .secret }
        let newSecrets = new.filter { $0.type == .secret }
        guard oldSecrets.count == newSecrets.count else { return false }
        let newByID = Dictionary(uniqueKeysWithValues: newSecrets.map { ($0.id, $0) })
        for lhs in oldSecrets {
            guard let rhs = newByID[lhs.id],
                  lhs.type == rhs.type,
                  lhs.required == rhs.required,
                  lhs.defaultValue == rhs.defaultValue,
                  lhs.credentialRole == rhs.credentialRole,
                  lhs.multiline == rhs.multiline else {
                return false
            }
        }
        return true
    }

    /// Structural/security field comparison: updating display copy, adding optional non-secret
    /// non-endpoint fields (e.g. an optional ACL selector), or updating options/defaults on
    /// non-endpoint fields stays eligible for silent automatic updates; any change to secrets,
    /// endpointFields, existing field types, field removals, or newly required fields requires approval.
    private static func fieldsAreUpgradeCompatible(
        from old: [PluginField],
        to new: [PluginField],
        endpointFields: Set<String>
    ) -> Bool {
        let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let newByID = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) })
        for lhs in old {
            guard let rhs = newByID[lhs.id],
                  lhs.type == rhs.type,
                  lhs.credentialRole == rhs.credentialRole,
                  lhs.multiline == rhs.multiline else {
                return false
            }
            if lhs.type == .secret || endpointFields.contains(lhs.id) {
                guard lhs.required == rhs.required,
                      lhs.defaultValue == rhs.defaultValue else {
                    return false
                }
                if endpointFields.contains(lhs.id) && lhs.options != rhs.options {
                    return false
                }
            } else {
                if !lhs.required && rhs.required { return false }
            }
        }
        for rhs in new where oldByID[rhs.id] == nil {
            if rhs.type == .secret || rhs.required || endpointFields.contains(rhs.id) {
                return false
            }
        }
        return true
    }

    /// Composer security boundary: targetField, mode, templates, templateRules, and part structure
    /// are immutable across silent updates; updating localized labels or non-URL part options
    /// (such as adding a new region ID into an already-approved template) auto-updates silently.
    private static func composerIsUpgradeCompatible(
        from old: PluginEndpointComposer?,
        to new: PluginEndpointComposer?
    ) -> Bool {
        switch (old, new) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            guard lhs.targetField == rhs.targetField,
                  lhs.mode == rhs.mode,
                  lhs.template == rhs.template,
                  lhs.templateRules == rhs.templateRules else {
                return false
            }
            let lhsParts = lhs.parts ?? []
            let rhsParts = rhs.parts ?? []
            guard lhsParts.count == rhsParts.count else { return false }
            for (lp, rp) in zip(lhsParts, rhsParts) {
                guard lp.id == rp.id,
                      lp.defaultValue == rp.defaultValue,
                      lp.pattern == rp.pattern,
                      lp.forbidPath == rp.forbidPath else {
                    return false
                }
                if lp.pattern == .url && lp.options != rp.options {
                    return false
                }
            }
            return true
        default:
            return false
        }
    }

    private static func presetsAreUpgradeCompatible(
        from old: [PluginPreset]?,
        to new: [PluginPreset]?,
        fields: [PluginField],
        endpointFields: Set<String>
    ) -> Bool {
        let lhsPresets = old ?? []
        let rhsPresets = new ?? []
        guard lhsPresets.count == rhsPresets.count else { return false }
        let fieldsByID = Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0) })
        for (lp, rp) in zip(lhsPresets, rhsPresets) {
            guard lp.id == rp.id,
                  lp.matchHostSuffixes == rp.matchHostSuffixes,
                  lp.matchHostContains == rp.matchHostContains,
                  composerIsUpgradeCompatible(from: lp.endpointComposer, to: rp.endpointComposer) else {
                return false
            }
            let lhsOverrides = lp.fieldOverrides ?? [:]
            let rhsOverrides = rp.fieldOverrides ?? [:]
            let allKeys = Set(lhsOverrides.keys).union(rhsOverrides.keys)
            for key in allKeys {
                let lo = lhsOverrides[key]
                let ro = rhsOverrides[key]
                guard lo?.defaultValue == ro?.defaultValue,
                      lo?.hiddenWhenDefault == ro?.hiddenWhenDefault else {
                    return false
                }
                if endpointFields.contains(key) || fieldsByID[key]?.type != .text {
                    if lo?.options != ro?.options { return false }
                }
            }
        }
        return true
    }

    /// Establish only after explicit user review or from app-embedded trusted
    /// update metadata. A plugin manifest cannot silently rebind its update URL.
    public func trustUpdateSource(_ source: PluginUpdateSource) throws {
        _ = try PluginNetworkPolicy.securePackageURL(source.indexURL)
        try withStore { state, cache in
            let package = try Self.resolve(id: source.pluginID, version: state.selectedVersions?[source.pluginID], root: root, state: state, cache: &cache)
            guard Self.record(package, state: state)?.trusted == true else { throw PluginFailure.untrusted }
            guard package.manifest.updateURL == source.indexURL else {
                throw PluginFailure.invalidPackage(L10n.tr("更新来源与当前使用版本不符，请重新审核该版本。"))
            }
            if state.updateSources == nil { state.updateSources = [:] }
            state.updateSources?[source.pluginID] = source
            state.revokedUpdateSources?.remove(source.pluginID)
        }
    }

    public func revokeUpdateSource(for id: String) throws {
        try withStore { state, _ in
            state.updateSources?.removeValue(forKey: id)
            if state.revokedUpdateSources == nil { state.revokedUpdateSources = [] }
            state.revokedUpdateSources?.insert(id)
        }
    }

    public func updateSource(for id: String) throws -> PluginUpdateSource? {
        try withStore { state, _ in state.updateSources?[id] }
    }

    /// A restoration hint suitable for configuration sync. Private URL query
    /// tokens and file-system paths never leave device-local metadata.
    public func sourceURL(for id: String) throws -> URL? {
        try withStore { state, cache in
            let package = try Self.resolve(id: id, version: state.selectedVersions?[id], root: root, state: state, cache: &cache)
            guard let value = Self.record(package, state: state)?.sourceURL,
                  var components = URLComponents(string: value), components.scheme == "https" else { return nil }
            components.query = nil; components.fragment = nil
            return components.url
        }
    }

    /// The root offer remains readable by legacy clients. Newer releases can require a newer host.
    private struct UpdateIndex: Decodable {
        let id: String?
        let version: String?
        let packageURL: String?
        let sha256: String?
        let minHostVersion: String?
        let releases: [PluginUpdateOffer]?

        var hasRootOffer: Bool {
            releases == nil || id != nil || version != nil || packageURL != nil || sha256 != nil || minHostVersion != nil
        }
    }

    static func compatibleOffer(_ data: Data, expectedPluginID: String,
                                hostVersion: String? = PluginHostCompatibility.currentVersion) throws -> PluginUpdateOffer? {
        guard data.count <= 64 * 1024 else { throw PluginFailure.resourceLimit }
        let index = try JSONDecoder().decode(UpdateIndex.self, from: data)
        if let releases = index.releases, releases.isEmpty { throw PluginFailure.changedPackage }
        var offers = index.releases ?? []
        guard offers.allSatisfy({ $0.minHostVersion != nil }) else { throw PluginFailure.changedPackage }
        if index.hasRootOffer {
            guard let id = index.id, let version = index.version, let packageURL = index.packageURL,
                  let sha256 = index.sha256, index.minHostVersion == nil else { throw PluginFailure.changedPackage }
            offers.append(PluginUpdateOffer(id: id, version: version, packageURL: packageURL, sha256: sha256))
        }
        var versions = Set<String>()
        var best: (version: PluginVersion, offer: PluginUpdateOffer)?
        for offer in offers {
            try validate(offer)
            guard offer.id == expectedPluginID, versions.insert(offer.version).inserted else {
                throw PluginFailure.invalidPackage(L10n.tr("升级描述身份不匹配"))
            }
            guard try PluginHostCompatibility.supports(offer.minHostVersion, on: hostVersion) else { continue }
            let version = try PluginVersion(offer.version)
            if best.map({ version > $0.version }) ?? true { best = (version, offer) }
        }
        return best?.offer
    }

    public static func decodeUpdateOffer(_ data: Data, expectedPluginID: String) throws -> PluginUpdateOffer {
        guard let offer = try compatibleOffer(data, expectedPluginID: expectedPluginID) else {
            throw PluginFailure.invalidPackage(L10n.tr("插件清单无效或版本不受支持"))
        }
        return offer
    }

    /// Safe HTTPS + SHA-256 update executor for an explicitly trusted update source.
    /// Schedulers must also consult automaticUpdatesEnabled. Permission, host, field,
    /// publisher, or updateURL changes always require separate local approval.
    public func installVerifiedUpdate(for id: String, allowPermissionChanges: Bool = false,
                                      requiresAutomaticUpdates: Bool = true) async throws -> PluginPackage? {
        try await installVerifiedUpdate(for: id, allowPermissionChanges: allowPermissionChanges,
                                        requiresAutomaticUpdates: requiresAutomaticUpdates, protocolClasses: nil)
    }

    func installVerifiedUpdate(for id: String, allowPermissionChanges: Bool = false,
                               requiresAutomaticUpdates: Bool = true,
                               protocolClasses: [AnyClass]?) async throws -> PluginPackage? {
        if requiresAutomaticUpdates, try !automaticUpdatesEnabled(for: id) { throw PluginFailure.automaticUpdatesDisabled }
        guard let (source, offer) = try await fetchNewOffer(for: id, protocolClasses: protocolClasses) else { return nil }
        let data = try await PackageDownload.fetch(
            PluginNetworkPolicy.securePackageURL(offer.packageURL),
            maximumBytes: PackageValidation.maximumPackageBytes,
            protocolClasses: protocolClasses
        )
        return try installVerifiedUpdate(offer: offer, packageArchive: data, source: source,
                                         allowPermissionChanges: allowPermissionChanges,
                                         requiresAutomaticUpdates: requiresAutomaticUpdates)
    }

    /// Downloads and verifies an update over HTTPS + SHA-256 for local review
    /// without authorizing execution, including when permissions expand.
    public func downloadVerifiedUpdate(for id: String) async throws -> PluginPackage? {
        try await downloadVerifiedUpdate(for: id, protocolClasses: nil)
    }

    func downloadVerifiedUpdate(for id: String, protocolClasses: [AnyClass]?) async throws -> PluginPackage? {
        guard let (source, offer) = try await fetchNewOffer(for: id, protocolClasses: protocolClasses) else { return nil }
        let data = try await PackageDownload.fetch(
            PluginNetworkPolicy.securePackageURL(offer.packageURL),
            maximumBytes: PackageValidation.maximumPackageBytes,
            protocolClasses: protocolClasses
        )
        return try stageVerifiedUpdate(offer: offer, packageArchive: data, source: source)
    }

    /// Checks a plugin's trusted update source. Compatible updates activate silently when
    /// automatic updates are enabled; updates that change fields or permissions are verified
    /// and staged untrusted for user approval; when automatic updates are off, the available
    /// offer is surfaced without downloading or activating anything.
    public func checkAndApplyAutomaticUpdate(for id: String) async throws -> PluginAutomaticUpdateOutcome {
        try await checkAndApplyAutomaticUpdate(for: id, protocolClasses: nil)
    }

    func checkAndApplyAutomaticUpdate(for id: String, protocolClasses: [AnyClass]?) async throws -> PluginAutomaticUpdateOutcome {
        let canCheck: Bool = try withStore { state, _ in
            state.disabledPlugins?.contains(id) != true && state.updateSources?[id] != nil
        }
        guard canCheck else { return .upToDate }
        guard let (source, offer) = try await fetchNewOffer(for: id, protocolClasses: protocolClasses) else {
            return .upToDate
        }
        let preflight: PluginAutomaticUpdateOutcome? = try withStore { state, cache in
            guard state.disabledPlugins?.contains(id) != true,
                  state.discardedDigests?["\(id)@\(offer.version)"] == nil else { return .upToDate }
            if let existing = state.packages.first(where: { $0.id == id && $0.version == offer.version }),
               !existing.trusted {
                let pkg = try Self.package(existing, root: root, cache: &cache)
                guard pkg.manifest.minHostVersion == offer.minHostVersion else { throw PluginFailure.changedPackage }
                return .approvalRequired(pkg)
            }
            let autoEnabled = state.automaticUpdates[id] ?? state.packages.contains { $0.id == id && $0.bundled == true }
            return autoEnabled ? nil : .available(offer)
        }
        if let preflight { return preflight }
        let data = try await PackageDownload.fetch(
            PluginNetworkPolicy.securePackageURL(offer.packageURL),
            maximumBytes: PackageValidation.maximumPackageBytes,
            protocolClasses: protocolClasses
        )
        return try applyAutomaticUpdate(offer: offer, packageArchive: data, source: source)
    }

    public func applyAutomaticUpdate(
        offer: PluginUpdateOffer,
        packageArchive: Data,
        source: PluginUpdateSource
    ) throws -> PluginAutomaticUpdateOutcome {
        try applyAutomaticUpdate(offer: offer, packageArchive: packageArchive, source: source, requireAutomaticUpdates: true)
    }

    /// Downloads and applies a verified update for a user-initiated update action (e.g. "Update"
    /// or "Update All") even when automatic background updates are turned off. Updates within the
    /// plugin's security boundary activate immediately; updates that expand security boundaries
    /// are staged untrusted for user review.
    public func applyManualVerifiedUpdate(for id: String) async throws -> PluginAutomaticUpdateOutcome {
        try await applyManualVerifiedUpdate(for: id, protocolClasses: nil)
    }

    func applyManualVerifiedUpdate(for id: String, protocolClasses: [AnyClass]?) async throws -> PluginAutomaticUpdateOutcome {
        guard let (source, offer) = try await fetchNewOffer(for: id, protocolClasses: protocolClasses) else {
            return .upToDate
        }
        let existingOutcome: PluginAutomaticUpdateOutcome? = try withStore { state, cache in
            guard let existing = state.packages.first(where: { $0.id == id && $0.version == offer.version }),
                  !existing.trusted else { return nil }
            let pkg = try Self.package(existing, root: root, cache: &cache)
            guard pkg.manifest.minHostVersion == offer.minHostVersion else { throw PluginFailure.changedPackage }
            let old = try Self.resolve(id: id, version: nil, root: root, state: state, cache: &cache)
            let needsApproval = Self.updateRequiresApproval(
                from: old.manifest,
                to: pkg.manifest,
                source: source,
                root: root,
                state: state,
                cache: &cache
            )
            if needsApproval {
                return .approvalRequired(pkg)
            }
            state.packages = state.packages.map { item in
                var copy = item
                if copy.id == id && copy.version == offer.version { copy.trusted = true }
                return copy
            }
            state.selectedVersions?.removeValue(forKey: id)
            return .installed(pkg)
        }
        if let existingOutcome { return existingOutcome }
        let data = try await PackageDownload.fetch(
            PluginNetworkPolicy.securePackageURL(offer.packageURL),
            maximumBytes: PackageValidation.maximumPackageBytes,
            protocolClasses: protocolClasses
        )
        return try applyAutomaticUpdate(offer: offer, packageArchive: data, source: source, requireAutomaticUpdates: false)
    }

    private func applyAutomaticUpdate(
        offer: PluginUpdateOffer,
        packageArchive: Data,
        source: PluginUpdateSource,
        requireAutomaticUpdates: Bool
    ) throws -> PluginAutomaticUpdateOutcome {
        try Self.validate(offer)
        try PluginHostCompatibility.require(offer.minHostVersion)
        guard offer.id == source.pluginID else { throw PluginFailure.invalidPackage(L10n.tr("升级描述身份不匹配")) }
        let snapshot = try Self.verifiedSnapshot(packageArchive, matching: offer)
        return try withStore { state, cache in
            guard state.disabledPlugins?.contains(source.pluginID) != true else { return .upToDate }
            guard try Self.isNewOffer(offer, source: source, root: root, state: state, cache: &cache) else {
                return .upToDate
            }
            if requireAutomaticUpdates {
                guard state.discardedDigests?["\(offer.id)@\(offer.version)"] == nil else { return .upToDate }
                let autoEnabled = state.automaticUpdates[source.pluginID]
                    ?? state.packages.contains { $0.id == source.pluginID && $0.bundled == true }
                guard autoEnabled else { return .available(offer) }
            }
            let old = try Self.resolve(id: source.pluginID, version: nil, root: root, state: state, cache: &cache)
            let needsApproval = Self.updateRequiresApproval(
                from: old.manifest,
                to: snapshot.manifest,
                source: source,
                root: root,
                state: state,
                cache: &cache
            )
            let package = try Self.install(
                snapshot,
                trust: !needsApproval,
                bundled: false,
                sourceURL: offer.packageURL,
                root: root,
                state: &state,
                cache: &cache
            )
            return needsApproval ? .approvalRequired(package) : .installed(package)
        }
    }

    private static func isOfficialBundledPlugin(
        id: String,
        source: PluginUpdateSource,
        root: URL,
        state: State,
        cache: inout VerifiedCache
    ) -> Bool {
        for item in state.packages where item.id == id && item.bundled == true {
            if let pkg = try? package(item, root: root, cache: &cache),
               pkg.manifest.publisher == "uPic",
               pkg.manifest.updateURL == source.indexURL {
                return true
            }
        }
        return false
    }

    private static func updateRequiresApproval(
        from old: PluginManifest,
        to new: PluginManifest,
        source: PluginUpdateSource,
        root: URL,
        state: State,
        cache: inout VerifiedCache
    ) -> Bool {
        if new.updateURL != source.indexURL { return true }
        if isOfficialBundledPlugin(id: source.pluginID, source: source, root: root, state: state, cache: &cache) {
            return requiresOfficialBundledUpgradeApproval(from: old, to: new)
        }
        return requiresUpgradeApproval(from: old, to: new)
    }

    private func fetchNewOffer(for id: String, protocolClasses: [AnyClass]? = nil) async throws -> (PluginUpdateSource, PluginUpdateOffer)? {
        let source = try withStore { state, _ in
            guard let source = state.updateSources?[id] else { throw PluginFailure.untrusted }
            return source
        }
        let offerData = try await PackageDownload.fetch(
            PluginNetworkPolicy.securePackageURL(source.indexURL),
            maximumBytes: 64 * 1024,
            protocolClasses: protocolClasses
        )
        guard let offer = try Self.compatibleOffer(offerData, expectedPluginID: source.pluginID) else { return nil }
        let newer = try withStore { state, cache in
            try Self.isNewOffer(offer, source: source, root: root, state: state, cache: &cache)
        }
        return newer ? (source, offer) : nil
    }

    /// Same verified path for pre-downloaded/cached packages. Supplying a source
    /// does not authorize it: it must match the device-local trusted-source record.
    public func installVerifiedUpdate(offer: PluginUpdateOffer, packageArchive: Data, source: PluginUpdateSource,
                                      allowPermissionChanges: Bool = false, requiresAutomaticUpdates: Bool = false) throws -> PluginPackage? {
        try applyVerifiedUpdate(offer: offer, packageArchive: packageArchive, source: source,
                                activate: true, allowPermissionChanges: allowPermissionChanges,
                                requiresAutomaticUpdates: requiresAutomaticUpdates)
    }

    func stageVerifiedUpdate(offer: PluginUpdateOffer, packageArchive: Data, source: PluginUpdateSource) throws -> PluginPackage? {
        try applyVerifiedUpdate(offer: offer, packageArchive: packageArchive, source: source,
                                activate: false, allowPermissionChanges: false)
    }

    private func applyVerifiedUpdate(offer: PluginUpdateOffer, packageArchive: Data, source: PluginUpdateSource,
                                     activate: Bool, allowPermissionChanges: Bool, requiresAutomaticUpdates: Bool = false) throws -> PluginPackage? {
        try Self.validate(offer)
        try PluginHostCompatibility.require(offer.minHostVersion)
        guard offer.id == source.pluginID else { throw PluginFailure.invalidPackage(L10n.tr("升级描述身份不匹配")) }
        let snapshot = try Self.verifiedSnapshot(packageArchive, matching: offer)
        return try withStore { state, cache in
            // Re-read authorization after both awaits; revocation or source
            // changes in the app or share process must take effect immediately.
            if requiresAutomaticUpdates {
                guard state.discardedDigests?["\(offer.id)@\(offer.version)"] == nil else { return nil }
                let enabled = state.disabledPlugins?.contains(source.pluginID) != true &&
                    (state.automaticUpdates[source.pluginID] ?? state.packages.contains { $0.id == source.pluginID && $0.bundled == true })
                guard enabled else { throw PluginFailure.automaticUpdatesDisabled }
            }
            guard try Self.isNewOffer(offer, source: source, root: root, state: state, cache: &cache) else { return nil }
            let old = try Self.resolve(id: source.pluginID, version: nil, root: root, state: state, cache: &cache)
            if activate {
                let needsApproval = Self.updateRequiresApproval(
                    from: old.manifest,
                    to: snapshot.manifest,
                    source: source,
                    root: root,
                    state: state,
                    cache: &cache
                )
                guard allowPermissionChanges || !needsApproval else {
                    throw PluginFailure.invalidPackage(L10n.tr("升级改变了权限或配置，需要再次确认"))
                }
            }
            return try Self.install(snapshot, trust: activate, bundled: false, sourceURL: offer.packageURL, root: root, state: &state, cache: &cache)
        }
    }

    private static func isNewOffer(_ offer: PluginUpdateOffer, source: PluginUpdateSource, root: URL, state: State, cache: inout VerifiedCache) throws -> Bool {
        guard state.updateSources?[source.pluginID] == source else { throw PluginFailure.untrusted }
        let old = try resolve(id: source.pluginID, version: nil, root: root, state: state, cache: &cache)
        guard record(old, state: state)?.trusted == true else { throw PluginFailure.untrusted }
        return try PluginVersion(offer.version) > PluginVersion(old.manifest.version)
    }

    public func checkForUpdate(for plugin: PluginPackage) async throws -> PluginUpdateOffer? {
        try await checkForUpdate(for: plugin, protocolClasses: nil)
    }

    func checkForUpdate(for plugin: PluginPackage, protocolClasses: [AnyClass]?) async throws -> PluginUpdateOffer? {
        _ = try withStore { state, cache in try Self.verifiedEntry(plugin, root: root, state: state, cache: &cache) }
        guard let updateURL = plugin.manifest.updateURL else { return nil }
        let data = try await PackageDownload.fetch(
            PluginNetworkPolicy.securePackageURL(updateURL),
            maximumBytes: 64 * 1024,
            protocolClasses: protocolClasses
        )
        guard let offer = try Self.compatibleOffer(data, expectedPluginID: plugin.manifest.id) else { return nil }
        guard try PluginVersion(offer.version) > PluginVersion(plugin.manifest.version) else { return nil }
        return offer
    }

    /// Manual offers are never automatically granted execution trust.
    public func install(update offer: PluginUpdateOffer, trust: Bool = false) async throws -> PluginPackage {
        try await install(update: offer, trust: trust, protocolClasses: nil)
    }

    func install(update offer: PluginUpdateOffer, trust: Bool = false, protocolClasses: [AnyClass]?) async throws -> PluginPackage {
        try Self.validate(offer)
        try PluginHostCompatibility.require(offer.minHostVersion)
        let data = try await PackageDownload.fetch(
            PluginNetworkPolicy.securePackageURL(offer.packageURL),
            maximumBytes: PackageValidation.maximumPackageBytes,
            protocolClasses: protocolClasses
        )
        let snapshot = try Self.verifiedSnapshot(data, matching: offer)
        return try withStore { state, cache in
            try Self.install(snapshot, trust: trust, bundled: false, sourceURL: offer.packageURL, root: root, state: &state, cache: &cache)
        }
    }

    /// Directory packages and ZIP packages have manifest.json directly at root.
    public func install(from source: URL, trust: Bool = false, expectedID: String? = nil,
                        expectedVersion: String? = nil) async throws -> PluginPackage {
        try Task.checkCancellation()
        let snapshot: Snapshot
        if source.isFileURL {
            let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw PluginFailure.invalidPackage(L10n.tr("包不能是符号链接")) }
            if values.isDirectory == true { snapshot = try Self.readPackage(source) }
            else { snapshot = try Self.snapshot(files: PluginArchive.decode(Self.readRegularFile(source, maximum: PackageValidation.maximumPackageBytes))) }
        } else {
            let data = try await PackageDownload.fetch(PluginNetworkPolicy.securePackageURL(source.absoluteString), maximumBytes: PackageValidation.maximumPackageBytes)
            snapshot = try Self.snapshot(files: PluginArchive.decode(data))
        }
        // Inspect and install the same validated snapshot; the caller's repair
        // target is checked before any catalog or package-directory mutation.
        guard expectedID == nil || snapshot.manifest.id == expectedID else { throw PluginFailure.unexpectedPlugin }
        guard expectedVersion == nil || snapshot.manifest.version == expectedVersion else { throw PluginFailure.unexpectedVersion }
        try Task.checkCancellation()
        return try withStore { state, cache in
            try Self.install(snapshot, trust: trust, bundled: false, sourceURL: source.isFileURL ? nil : source.absoluteString, root: root, state: &state, cache: &cache)
        }
    }

    func authorizedSource(for plugin: PluginPackage) throws -> String {
        try withStore { state, cache in
            let verified = try Self.verifiedEntry(plugin, root: root, state: state, cache: &cache)
            guard Self.record(plugin, state: state)?.trusted == true else { throw PluginFailure.untrusted }
            return verified.source
        }
    }

    private static func record(_ plugin: PluginPackage, state: State) -> Installed? {
        state.packages.first { $0.id == plugin.manifest.id && $0.version == plugin.manifest.version }
    }
    private static func resolve(id: String, version: String?, root: URL, state: State, cache: inout VerifiedCache,
                                inventory: [String: PluginPackage] = [:]) throws -> PluginPackage {
        try withCompatibleRecord(id: id, version: version, state: state) { candidate in
            if let cached = inventory["\(id)@\(candidate.version)"] { return cached }
            return try package(candidate, root: root, cache: &cache)
        }
    }

    private static func withCompatibleRecord<Result>(id: String, version: String?, state: State,
                                                      load: (Installed) throws -> Result) throws -> Result {
        let candidates = state.packages.filter { $0.id == id && (version == nil || $0.version == version) }.sorted {
            if version == nil && $0.trusted != $1.trusted { return $0.trusted }
            return (try! PluginVersion($0.version)) > (try! PluginVersion($1.version))
        }
        // After a host downgrade an unpinned destination can still use its older trusted version.
        for (index, candidate) in candidates.enumerated() {
            do { return try load(candidate) }
            catch PluginFailure.requiresHostVersion(let minimum) {
                guard version == nil, index + 1 < candidates.count, candidates[index + 1].trusted else {
                    throw PluginFailure.requiresHostVersion(minimum)
                }
            }
        }
        throw PluginFailure.notInstalled
    }
    private static func inventory(root: URL, records: [Installed], cache: inout VerifiedCache) throws -> PluginCatalogInventory {
        var packages: [PluginPackage] = [], issues: [PluginCatalogIssue] = []
        for installed in records {
            try Task.checkCancellation()
            try FileRuntimeActivity.checkCurrent()
            do { packages.append(try package(installed, root: root, cache: &cache)) }
            catch is CancellationError { throw CancellationError() }
            catch { issues.append(PluginCatalogIssue(pluginID: installed.id, version: installed.version, error: error)) }
        }
        packages.sort {
            if $0.manifest.id != $1.manifest.id { return $0.manifest.id < $1.manifest.id }
            return (try! PluginVersion($0.manifest.version)) > (try! PluginVersion($1.manifest.version))
        }
        issues.sort { $0.id < $1.id }
        return PluginCatalogInventory(packages: packages, issues: issues)
    }
    private static func package(_ installed: Installed, root: URL, cache: inout VerifiedCache) throws -> PluginPackage {
        try loadInstalled(installed, root: root, cache: &cache).package
    }
    private static func loadInstalled(_ installed: Installed, root: URL, cache: inout VerifiedCache) throws -> (package: PluginPackage, source: String) {
        try Task.checkCancellation()
        try FileRuntimeActivity.checkCurrent()
        let location = directory(id: installed.id, version: installed.version, root: root)
        let key = CacheKey(id: installed.id, version: installed.version, digest: installed.digest)
        if let cached = cache.entries[key], isStampValid(cached) {
            cache.cacheHitCount += 1
            let pkg = PluginPackage(manifest: cached.manifest, directory: location, isBundled: installed.bundled == true,
                                    localizationCatalogs: cached.localizationCatalogs)
            return (pkg, cached.source)
        }
        cache.entries.removeValue(forKey: key)
        cache.fullReadCount += 1
        let snapshot = try readPackage(location)
        guard snapshot.digest == installed.digest, snapshot.manifest.id == installed.id,
              snapshot.manifest.version == installed.version else { throw PluginFailure.changedPackage }
        guard let source = snapshot.source else { throw PluginFailure.invalidPackage(L10n.tr("入口不是 UTF-8 JavaScript")) }
        if !snapshot.entryStamps.isEmpty, let parentStamps = captureParentStamps(id: installed.id, root: root) {
            cache.entries[key] = CachedPackage(
                manifest: snapshot.manifest,
                localizationCatalogs: snapshot.localizationCatalogs,
                source: source,
                directory: location,
                parentStamps: parentStamps,
                entryStamps: snapshot.entryStamps
            )
        }
        let pkg = PluginPackage(manifest: snapshot.manifest, directory: location, isBundled: installed.bundled == true,
                                localizationCatalogs: snapshot.localizationCatalogs)
        return (pkg, source)
    }
    private static func verifiedEntry(_ plugin: PluginPackage, root: URL, state: State, cache: inout VerifiedCache) throws -> (package: PluginPackage, source: String) {
        try Task.checkCancellation()
        try FileRuntimeActivity.checkCurrent()
        guard let stored = record(plugin, state: state) else { throw PluginFailure.notInstalled }
        guard plugin.isBundled == (stored.bundled == true) else { throw PluginFailure.untrusted }
        let expected = directory(id: stored.id, version: stored.version, root: root)
        guard expected.standardizedFileURL == plugin.directory.standardizedFileURL else { throw PluginFailure.changedPackage }
        let loaded = try loadInstalled(stored, root: root, cache: &cache)
        guard loaded.package.manifest == plugin.manifest else { throw PluginFailure.changedPackage }
        return loaded
    }

    private static func captureParentStamps(id: String, root: URL) -> [ParentDirStamp]? {
        let packagesDir = root.appendingPathComponent("packages", isDirectory: true)
        let pluginDir = packagesDir.appendingPathComponent(id, isDirectory: true)
        var stamps: [ParentDirStamp] = []
        for url in [root, packagesDir, pluginDir] {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
            stamps.append(ParentDirStamp(path: url.path, dev: info.st_dev, inode: info.st_ino))
        }
        return stamps
    }

    private static func isStampValid(_ cached: CachedPackage) -> Bool {
        guard !cached.parentStamps.isEmpty, !cached.entryStamps.isEmpty else { return false }
        for parent in cached.parentStamps {
            var info = stat()
            guard lstat(parent.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR,
                  info.st_dev == parent.dev,
                  info.st_ino == parent.inode else { return false }
        }
        for entry in cached.entryStamps {
            let fullPath = entry.relativePath.isEmpty
                ? cached.directory.path
                : cached.directory.appendingPathComponent(entry.relativePath).path
            var info = stat()
            guard lstat(fullPath, &info) == 0,
                  info.st_dev == entry.dev,
                  info.st_ino == entry.inode,
                  info.st_mode == entry.mode,
                  info.st_size == entry.size,
                  info.st_nlink == entry.nlink,
                  info.st_mtimespec.tv_sec == entry.mtimeSec,
                  info.st_mtimespec.tv_nsec == entry.mtimeNsec,
                  info.st_ctimespec.tv_sec == entry.ctimeSec,
                  info.st_ctimespec.tv_nsec == entry.ctimeNsec else { return false }
        }
        return true
    }

    private static func makeEntryStamp(relativePath: String, info: stat) -> EntryStamp {
        EntryStamp(
            relativePath: relativePath,
            dev: info.st_dev,
            inode: info.st_ino,
            mode: info.st_mode,
            size: info.st_size,
            nlink: info.st_nlink,
            mtimeSec: info.st_mtimespec.tv_sec,
            mtimeNsec: info.st_mtimespec.tv_nsec,
            ctimeSec: info.st_ctimespec.tv_sec,
            ctimeNsec: info.st_ctimespec.tv_nsec
        )
    }

    private static func install(_ snapshot: Snapshot, trust: Bool, bundled: Bool, sourceURL: String? = nil, root: URL, state: inout State, cache: inout VerifiedCache) throws -> PluginPackage {
        try Task.checkCancellation()
        try FileRuntimeActivity.checkCurrent()
        let manifest = snapshot.manifest
        let destination = directory(id: manifest.id, version: manifest.version, root: root)
        if let digest = state.discardedDigests?.removeValue(forKey: "\(manifest.id)@\(manifest.version)") {
            guard digest == snapshot.digest else { throw PluginFailure.alreadyInstalled }
        }
        if let index = state.packages.firstIndex(where: { $0.id == manifest.id && $0.version == manifest.version }) {
            guard state.packages[index].digest == snapshot.digest else { throw PluginFailure.alreadyInstalled }
            let original = PluginPackage(manifest: manifest, directory: destination, isBundled: state.packages[index].bundled == true,
                                         localizationCatalogs: snapshot.localizationCatalogs)
            let unchanged: Bool
            do { _ = try verifiedEntry(original, root: root, state: state, cache: &cache); unchanged = true }
            catch is CancellationError { throw CancellationError() }
            catch { unchanged = false }
            if !unchanged {
                // Restore only the exact originally registered bytes. A repair
                // is not a trust/source/selection change, even when the caller
                // requested trust or supplied a newer download location.
                try restore(snapshot, root: root)
                cache.entries.removeValue(forKey: CacheKey(id: manifest.id, version: manifest.version, digest: snapshot.digest))
                _ = try verifiedEntry(original, root: root, state: state, cache: &cache)
                return original
            }
            // Fast-path already-installed matching bundled packages: trust, bundled
            // flag, and sourceURL do not change, avoiding redundant directory walks.
            if bundled && state.packages[index].bundled == true && sourceURL == nil {
                if trust,
                   state.packages[index].trusted,
                   state.updateSources?[manifest.id] == nil,
                   state.revokedUpdateSources?.contains(manifest.id) != true,
                   manifest.updateURL != nil {
                    if state.packages.filter({ $0.id == manifest.id && $0.trusted }).count == 1 {
                        try bindInitialUpdateSource(manifest, state: &state)
                    } else {
                        let previous = try previousTrustedManifest(id: manifest.id, root: root, state: &state, cache: &cache)
                        try reconcileUpdateSource(id: manifest.id, previous: previous, root: root, state: &state, cache: &cache)
                    }
                }
                return original
            }
            let previous = try previousTrustedManifest(id: manifest.id, root: root, state: &state, cache: &cache)
            // Reopening an app must not undo explicit execution revocation of
            // the same bundled bytes. A fresh bundled version is reviewed with
            // the app release; manual trust remains an explicit separate action.
            if trust && !(bundled && state.packages[index].bundled == true) { state.packages[index].trusted = true }
            if bundled { state.packages[index].bundled = true }
            if let sourceURL { state.packages[index].sourceURL = sourceURL }
            let package = PluginPackage(manifest: manifest, directory: destination, isBundled: state.packages[index].bundled == true,
                                        localizationCatalogs: snapshot.localizationCatalogs)
            _ = try verifiedEntry(package, root: root, state: state, cache: &cache)
            if trust { try reconcileUpdateSource(id: manifest.id, previous: previous, root: root, state: &state, cache: &cache) }
            return package
        }
        let previous = try previousTrustedManifest(id: manifest.id, root: root, state: &state, cache: &cache)
        if FileManager.default.fileExists(atPath: destination.path) {
            // Recover a completed immutable copy if the process died before
            // committing catalog.json; never trust unrelated contents there.
            guard try readPackage(destination).digest == snapshot.digest else { throw PluginFailure.alreadyInstalled }
        } else {
            let staging = root.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            var ownsStaging = true
            defer { if ownsStaging { try? FileManager.default.removeItem(at: staging) } }
            for (path, data) in snapshot.files {
                try Task.checkCancellation()
                try FileRuntimeActivity.checkCurrent()
                let target = staging.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: [.atomic])
            }
            try Task.checkCancellation()
            try FileRuntimeActivity.checkCurrent()
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: staging, to: destination)
            // Ownership moved to the immutable package location. Do not create
            // an otherwise ignored Cocoa ENOENT by deleting the old path.
            ownsStaging = false
        }
        state.packages.append(Installed(id: manifest.id, version: manifest.version, digest: snapshot.digest, trusted: trust, bundled: bundled, sourceURL: sourceURL))
        if trust { try reconcileUpdateSource(id: manifest.id, previous: previous, root: root, state: &state, cache: &cache) }
        return PluginPackage(manifest: manifest, directory: destination, isBundled: bundled,
                             localizationCatalogs: snapshot.localizationCatalogs)
    }

    /// Restore an indexed version from a digest-matching snapshot, without an
    /// interval where its directory is absent. Relative directory descriptors
    /// prevent a damaged parent symlink from redirecting writes outside the catalog.
    /// On unsupported filesystems or write failure, fail without a delete/copy fallback.
    private static func restore(_ snapshot: Snapshot, root: URL) throws {
        try Task.checkCancellation()
        try FileRuntimeActivity.checkCurrent()
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(rootFD) }
        let packagesFD = try repairDirectory("packages", relativeTo: rootFD)
        defer { close(packagesFD) }
        let parentFD = try repairDirectory(snapshot.manifest.id, relativeTo: packagesFD)
        defer { close(parentFD) }
        let stagingName = "repair-\(UUID().uuidString)"
        guard mkdirat(rootFD, stagingName, S_IRWXU) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let staging = root.appendingPathComponent(stagingName, isDirectory: true)
        var ownsStaging = true
        defer { if ownsStaging { try? FileManager.default.removeItem(at: staging) } }
        for (path, data) in snapshot.files {
            try Task.checkCancellation()
            try FileRuntimeActivity.checkCurrent()
            let target = staging.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: [.atomic])
        }
        guard try readPackage(staging).digest == snapshot.digest else { throw PluginFailure.changedPackage }
        try Task.checkCancellation()
        try FileRuntimeActivity.checkCurrent()
        if renameatx_np(rootFD, stagingName, parentFD, snapshot.manifest.version, UInt32(RENAME_SWAP)) != 0 {
            // Missing files/directories are recoverable too. RENAME_EXCL never
            // replaces a destination that unexpectedly appeared after the swap.
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard renameatx_np(rootFD, stagingName, parentFD, snapshot.manifest.version, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            ownsStaging = false
        }
        // A successful swap leaves the damaged old directory at staging and
        // still needs cleanup; an exclusive move consumes the staging path.
    }

    /// Open/create a single known catalog directory without following symlinks.
    private static func repairDirectory(_ name: String, relativeTo parentFD: Int32) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW
        let descriptor = openat(parentFD, name, flags)
        if descriptor >= 0 { return descriptor }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if mkdirat(parentFD, name, S_IRWXU) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let created = openat(parentFD, name, flags)
        guard created >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return created
    }

    private static func withStore<T>(root: URL, _ operation: (inout State) throws -> T) throws -> (result: T, changed: Bool) {
        let outcome: (result: T, changed: Bool) = try FileRuntimeActivity.critical(reason: "uPic Plugin Catalog") { activity in
            try Task.checkCancellation()
            let lockURL = root.appendingPathComponent("catalog.lock")
            let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { throw PluginFailure.invalidPackage(L10n.tr("无法锁定插件目录")) }
            defer { close(descriptor) }
            try activity.acquireLock(descriptor)
            defer { _ = flock(descriptor, LOCK_UN) }
            let stateURL = root.appendingPathComponent("catalog.json")
            var state = State()
            if FileManager.default.fileExists(atPath: stateURL.path) {
                state = try JSONDecoder().decode(State.self, from: readRegularFile(stateURL, maximum: 1024 * 1024))
            }
            guard state.packages.count <= 2048 else { throw PluginFailure.resourceLimit }
            for stored in state.packages {
                try FileRuntimeActivity.checkCurrent()
                try PackageValidation.manifest(PluginManifest(id: stored.id, name: "Installed", version: stored.version))
                guard stored.digest.count == 64 else { throw PluginFailure.invalidPackage(L10n.tr("安装记录损坏")) }
            }
            let previous = state
            let result = try operation(&state)
            try Task.checkCancellation()
            try activity.check()
            let changed = previous != state
            if changed {
                let encoded = try JSONEncoder().encode(state)
                guard encoded.count <= 1024 * 1024 else { throw PluginFailure.resourceLimit }
                try encoded.write(to: stateURL, options: [.atomic])
                // A failed catalog write must leave every indexed package intact.
                // Retire discarded files before releasing the cross-process lock.
                if state.packages.count < previous.packages.count {
                    for record in previous.packages where state.discardedDigests?["\(record.id)@\(record.version)"] == record.digest {
                        removeDiscardedFiles(record, root: root)
                    }
                }
            }
            return (result, changed)
        }
        if outcome.changed {
            CatalogDarwinNotificationHub.shared.post()
        }
        return outcome
    }
    /// Never follow a substituted package parent outside the catalog. If file
    /// cleanup fails, the unindexed copy is still subject to digest checks.
    private static func removeDiscardedFiles(_ record: Installed, root: URL) {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW
        let rootFD = open(root.path, flags)
        guard rootFD >= 0 else { return }
        defer { close(rootFD) }
        let packagesFD = openat(rootFD, "packages", flags)
        guard packagesFD >= 0 else { return }
        defer { close(packagesFD) }
        let parentFD = openat(packagesFD, record.id, flags)
        guard parentFD >= 0 else { return }
        defer { close(parentFD) }
        let retired = "discard-\(UUID())"
        guard renameatx_np(parentFD, record.version, rootFD, retired, UInt32(RENAME_EXCL)) == 0 else { return }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(retired))
    }

    private static func directory(id: String, version: String, root: URL) -> URL {
        root.appendingPathComponent("packages", isDirectory: true).appendingPathComponent(id, isDirectory: true).appendingPathComponent(version, isDirectory: true)
    }
    private static func verifiedSnapshot(_ archive: Data, matching offer: PluginUpdateOffer) throws -> Snapshot {
        guard PackageValidation.digest(archive) == offer.sha256 else { throw PluginFailure.changedPackage }
        let snapshot = try snapshot(files: PluginArchive.decode(archive))
        guard snapshot.manifest.id == offer.id, snapshot.manifest.version == offer.version,
              snapshot.manifest.minHostVersion == offer.minHostVersion else { throw PluginFailure.changedPackage }
        return snapshot
    }

    private static func validate(_ offer: PluginUpdateOffer) throws {
        try PackageValidation.manifest(PluginManifest(id: offer.id, name: "Update", version: offer.version))
        guard offer.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw PluginFailure.invalidPackage(L10n.tr("更新摘要无效")) }
        _ = try PluginNetworkPolicy.securePackageURL(offer.packageURL)
    }
    private static func trustedManifest(id: String, root: URL, state: State, cache: inout VerifiedCache) throws -> PluginManifest? {
        guard state.packages.contains(where: { $0.id == id && $0.trusted }) else { return nil }
        return try resolve(id: id, version: nil, root: root, state: state, cache: &cache).manifest
    }
    /// A repair can install a new immutable version even if an older trusted
    /// package is unreadable. Unknown previous identity cannot authorize an
    /// update source, including when the new manifest declares the same URL.
    private static func previousTrustedManifest(id: String, root: URL, state: inout State, cache: inout VerifiedCache) throws -> PluginManifest? {
        do { return try trustedManifest(id: id, root: root, state: state, cache: &cache) }
        catch is CancellationError { throw CancellationError() }
        catch { invalidateUpdateSource(id: id, state: &state); return nil }
    }
    private static func invalidateUpdateSource(id: String, state: inout State) {
        state.updateSources?.removeValue(forKey: id)
        if state.revokedUpdateSources == nil { state.revokedUpdateSources = [] }
        state.revokedUpdateSources?.insert(id)
        state.automaticUpdates[id] = false
    }
    private static func reconcileUpdateSource(id: String, previous: PluginManifest?, root: URL, state: inout State, cache: inout VerifiedCache) throws {
        let current: PluginManifest?
        do { current = try trustedManifest(id: id, root: root, state: state, cache: &cache) }
        catch is CancellationError { throw CancellationError() }
        catch { invalidateUpdateSource(id: id, state: &state); return }
        if state.updateSources?[id] != nil, current == nil || (previous != nil &&
            (previous?.updateURL != current?.updateURL || previous?.publisher != current?.publisher)) {
            invalidateUpdateSource(id: id, state: &state)
        }
        if let current { try bindInitialUpdateSource(current, state: &state) }
    }
    private static func bindInitialUpdateSource(_ manifest: PluginManifest, state: inout State) throws {
        guard state.updateSources?[manifest.id] == nil,
              state.revokedUpdateSources?.contains(manifest.id) != true,
              let indexURL = manifest.updateURL else { return }
        let source = PluginUpdateSource(pluginID: manifest.id, indexURL: indexURL)
        _ = try PluginNetworkPolicy.securePackageURL(indexURL)
        if state.updateSources == nil { state.updateSources = [:] }
        state.updateSources?[manifest.id] = source
    }

    private static func readPackage(_ directory: URL) throws -> Snapshot {
        do { return try readPackageContents(directory) }
        catch is CancellationError { throw CancellationError() }
        catch let error as PluginFailure { throw error }
        catch { throw PluginFailure.invalidPackage(L10n.tr("无法读取插件包，请重新安装该版本。")) }
    }
    private static func readPackageContents(_ directory: URL) throws -> Snapshot {
        try Task.checkCancellation()
        try FileRuntimeActivity.checkCurrent()
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory.isFileURL, values.isDirectory == true, values.isSymbolicLink != true else { throw PluginFailure.invalidPackage(L10n.tr("必须是普通包目录")) }
        var rootInfo = stat()
        guard lstat(directory.path, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw PluginFailure.invalidPackage(L10n.tr("必须是普通包目录"))
        }
        var entryStamps: [EntryStamp] = [makeEntryStamp(relativePath: "", info: rootInfo)]
        let base = directory.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys) else { throw PluginFailure.invalidPackage(L10n.tr("无法读取包目录")) }
        var files: [String: Data] = [:]
        var byteCount = 0; var entryCount = 0
        var paths = Set<String>()
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            try FileRuntimeActivity.checkCurrent()
            entryCount += 1
            guard entryCount <= PackageValidation.maximumFiles else { throw PluginFailure.resourceLimit }
            let filePath = file.standardizedFileURL.path
            guard filePath.hasPrefix(prefix) else { throw PluginFailure.invalidPackage(L10n.tr("包路径越界")) }
            let path = String(filePath.dropFirst(prefix.count))
            try PackageValidation.path(path)
            guard paths.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw PluginFailure.invalidPackage(L10n.tr("包内路径重复")) }
            let values = try file.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink != true else { throw PluginFailure.invalidPackage(L10n.tr("禁止符号链接")) }
            if values.isDirectory == true {
                var dirInfo = stat()
                guard lstat(file.path, &dirInfo) == 0, (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
                    throw PluginFailure.invalidPackage(L10n.tr("禁止符号链接"))
                }
                entryStamps.append(makeEntryStamp(relativePath: path, info: dirInfo))
                continue
            }
            guard values.isRegularFile == true else { throw PluginFailure.invalidPackage(L10n.tr("禁止特殊文件")) }
            let (data, fileInfo) = try readRegularFileWithStat(file, maximum: PackageValidation.maximumEntryBytes)
            entryStamps.append(makeEntryStamp(relativePath: path, info: fileInfo))
            byteCount += data.count
            guard byteCount <= PackageValidation.maximumPackageBytes else { throw PluginFailure.resourceLimit }
            files[path] = data
        }
        var postRootInfo = stat()
        let stableStamps: [EntryStamp]
        if lstat(directory.path, &postRootInfo) == 0,
           makeEntryStamp(relativePath: "", info: postRootInfo) == entryStamps[0] {
            stableStamps = entryStamps
        } else {
            stableStamps = []
        }
        return try snapshot(files: files, entryStamps: stableStamps)
    }
    private static func readRegularFile(_ url: URL, maximum: Int) throws -> Data {
        try readRegularFileWithStat(url, maximum: maximum).data
    }
    private static func readRegularFileWithStat(_ url: URL, maximum: Int) throws -> (data: Data, info: stat) {
        try FileRuntimeActivity.checkCurrent()
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw PluginFailure.invalidPackage(L10n.tr("无法读取普通文件")) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else { throw PluginFailure.invalidPackage(L10n.tr("禁止链接与特殊文件")) }
        guard attributes.st_size >= 0, attributes.st_size <= maximum else { throw PluginFailure.resourceLimit }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else { throw PluginFailure.resourceLimit }
        return (data, attributes)
    }
    private static func snapshot(files: [String: Data], entryStamps: [EntryStamp] = []) throws -> Snapshot {
        guard let data = files["manifest.json"], data.count <= 256 * 1024 else { throw PluginFailure.invalidPackage(L10n.tr("缺少根目录 manifest.json")) }
        let manifest: PluginManifest
        do { manifest = try JSONDecoder().decode(PluginManifest.self, from: data) }
        catch { throw PluginFailure.invalidPackage(L10n.tr("manifest.json 无法解析")) }
        try PackageValidation.manifest(manifest)
        let localizationCatalogs = try PluginLocalizationValidation.catalogs(manifest: manifest, files: files)
        guard let source = files[manifest.entry], !source.isEmpty, String(data: source, encoding: .utf8) != nil else { throw PluginFailure.invalidPackage(L10n.tr("缺少 UTF-8 入口脚本")) }
        var digestInput = Data()
        for path in files.keys.sorted() {
            try Task.checkCancellation()
            try FileRuntimeActivity.checkCurrent()
            try PackageValidation.path(path)
            digestInput.append(contentsOf: path.utf8); digestInput.append(0)
            digestInput.append(contentsOf: PackageValidation.digest(files[path]!).utf8); digestInput.append(0)
        }
        return Snapshot(manifest: manifest, files: files, digest: PackageValidation.digest(digestInput),
                        localizationCatalogs: localizationCatalogs, entryStamps: entryStamps)
    }

    static var activeCatalogDarwinObserverCount: Int {
        CatalogDarwinNotificationHub.shared.observerCount
    }

    static func postCatalogChangedDarwinNotification() {
        CatalogDarwinNotificationHub.shared.post()
    }
}

private final class CatalogChangeBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [UUID: @Sendable () -> Void] = [:]

    func subscribe(_ handler: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let id = UUID()
        lock.withLock { handlers[id] = handler }
        return { [weak self] in
            self?.lock.withLock { _ = self?.handlers.removeValue(forKey: id) }
        }
    }

    func broadcast() {
        let current = lock.withLock { Array(handlers.values) }
        for handler in current {
            handler()
        }
    }
}

private final class CatalogDarwinNotificationHub: @unchecked Sendable {
    static let shared = CatalogDarwinNotificationHub()
    static let notificationName = "group.svend.uPic.catalogChanged"

    private let registrationLock = NSLock()
    private var isRegistered = false

    private let handlersLock = NSLock()
    private var handlers: [UUID: @Sendable () -> Void] = [:]

    private init() {}

    func post() {
        guard let center = CFNotificationCenterGetDarwinNotifyCenter() else { return }
        CFNotificationCenterPostNotification(center, CFNotificationName(Self.notificationName as CFString), nil, nil, true)
    }

    func addObserver(_ handler: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let token = UUID()
        registrationLock.lock()
        handlersLock.withLock { handlers[token] = handler }
        if !isRegistered, let center = CFNotificationCenterGetDarwinNotifyCenter() {
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterAddObserver(
                center,
                observer,
                catalogDarwinNotificationCallback,
                Self.notificationName as CFString,
                nil,
                .deliverImmediately
            )
            isRegistered = true
        }
        registrationLock.unlock()
        return { [weak self] in
            self?.removeObserver(token)
        }
    }

    private func removeObserver(_ token: UUID) {
        registrationLock.lock()
        defer { registrationLock.unlock() }
        let isEmpty = handlersLock.withLock { () -> Bool in
            handlers.removeValue(forKey: token)
            return handlers.isEmpty
        }
        if isEmpty, isRegistered, let center = CFNotificationCenterGetDarwinNotifyCenter() {
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterRemoveObserver(
                center,
                observer,
                CFNotificationName(Self.notificationName as CFString),
                nil
            )
            isRegistered = false
        }
    }

    var observerCount: Int {
        handlersLock.withLock { handlers.count }
    }

    fileprivate func dispatch() {
        let current = handlersLock.withLock { Array(handlers.values) }
        for handler in current {
            handler()
        }
    }
}

private let catalogDarwinNotificationCallback: CFNotificationCallback = { _, observer, _, _, _ in
    guard let observer else { return }
    let hub = Unmanaged<CatalogDarwinNotificationHub>.fromOpaque(observer).takeUnretainedValue()
    hub.dispatch()
}
