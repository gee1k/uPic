import Foundation
import Observation
import UniformTypeIdentifiers
import UPicDomain
import UPicLocalization
import UPicPlugins

/// Receives file and media representations from an external drag session.
///
/// This component only prepares private local copies. The caller captures its
/// upload selection before awaiting, authorizes through AppModel, and passes
/// that same selection to the normal upload queue. It never fetches a web URL.
@MainActor public enum IOSDropFiles {
    /// Broad data types let Files and Photos advertise arbitrary documents;
    /// `classify` and `canReceive` then reject URL-only providers rather than
    /// treating their serialized URL as a file.
    public static let acceptedTypes: [UTType] = [
        .upicPlugin, .fileURL, .image, .movie, .audio, .data
    ]

    public static let acceptedTypeIdentifiers = acceptedTypes.map(\.identifier)

    public enum DropIntent: Sendable, Equatable {
        case unsupported
        case upload
        case pluginInstall
        case mixed
    }

    public enum FailureReason: Sendable, Equatable {
        case unsupported
        case unreadable
    }

    /// Index refers to the original drag order, including unsupported items.
    /// Do not expose provider errors or filesystem paths in UI error copy.
    public struct Failure: Sendable, Equatable {
        public let index: Int
        public let reason: FailureReason
    }

    /// The caller owns `files` until AppModel has finished staging them.
    /// Always call `cleanUp` in a defer, including admission failure.
    public struct Batch: Sendable {
        public let files: [URL]
        public let failures: [Failure]
    }

    /// Synchronous drag-session classification without requesting provider bytes.
    /// Separates `.upicplugin` packages from uploadable files so app-wide drops
    /// route plugins to installation and never upload them as ordinary files.
    public static func classify(_ providers: [NSItemProvider]) -> DropIntent {
        var hasPlugin = false
        var hasUpload = false
        for provider in providers {
            if isPluginPackageProvider(provider) {
                hasPlugin = true
            } else if representation(for: provider) != nil {
                hasUpload = true
            }
        }
        switch (hasPlugin, hasUpload) {
        case (true, true): return .mixed
        case (true, false): return .pluginInstall
        case (false, true): return .upload
        case (false, false): return .unsupported
        }
    }

    /// Synchronous admission check used by drop validation and execution.
    public static func canAccept(
        intent: DropIntent,
        targetIsReady: Bool,
        isBusy: Bool,
        hasBlockingModal: Bool
    ) -> Bool {
        guard !hasBlockingModal, !isBusy else { return false }
        switch intent {
        case .unsupported: return false
        case .pluginInstall: return true
        case .upload, .mixed: return targetIsReady
        }
    }

    /// This is a synchronous preflight only; it makes no provider requests.
    public static func canReceive(_ providers: [NSItemProvider]) -> Bool {
        classify(providers) != .unsupported
    }

    public static func partitionReceivedFiles(_ files: [URL]) -> (pluginPackages: [URL], uploadFiles: [URL]) {
        var plugins: [URL] = []
        var uploads: [URL] = []
        for file in files {
            if PluginPackageFormat.isLocalPackageFile(file) {
                plugins.append(file)
            } else {
                uploads.append(file)
            }
        }
        return (plugins, uploads)
    }

    /// Copies a dropped `.upicplugin` file into the app’s Documents/Inbox directory
    /// so `PluginsView` can read and automatically remove it after `cleanUp(_:)`
    /// deletes the transient drop staging root.
    static func stagePluginPackageForInstall(_ source: URL, inboxDirectory: URL? = nil) throws -> URL {
        guard PluginPackageFormat.isLocalPackageFile(source) else {
            throw ReceiveError.unavailable
        }
        let inbox: URL
        if let inboxDirectory {
            inbox = inboxDirectory
        } else {
            guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw ReceiveError.unavailable
            }
            inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        }
        try FileManager.default.createDirectory(
            at: inbox,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let originalName = source.lastPathComponent
        let sanitizedStem = (originalName as NSString).deletingPathExtension
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedStem = clampUTF8Stem(sanitizedStem.isEmpty ? "plugin" : sanitizedStem, maxBytes: 180)
        let destination = inbox.appendingPathComponent(
            "\(UUID().uuidString)-\(clampedStem).\(PluginPackageFormat.fileExtension)"
        )
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private static func clampUTF8Stem(_ stem: String, maxBytes: Int) -> String {
        guard stem.utf8.count > maxBytes else { return stem }
        var result = ""
        var used = 0
        for scalar in stem.unicodeScalars {
            let scalarBytes = String(scalar).utf8.count
            if used + scalarBytes > maxBytes { break }
            result.unicodeScalars.append(scalar)
            used += scalarBytes
        }
        return result.isEmpty ? "plugin" : result
    }

    /// Receives sequentially to preserve order and avoid decoding multiple
    /// large Photos payloads concurrently. File representations are copied
    /// inside their callback, before the provider can remove its temporary URL.
    /// A failed item does not discard other readable items. Cancellation does.
    public static func receive(_ providers: [NSItemProvider],
                               didPrepare: ((Int, Int) -> Void)? = nil) async throws -> Batch {
        try Task.checkCancellation()
        guard !providers.isEmpty else { return Batch(files: [], failures: []) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uPicShare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        var completed = false
        var files: [URL] = []
        var failures: [Failure] = []
        defer { if !completed || files.isEmpty { SharedFileCopy.removeRoot(root) } }
        for (index, provider) in providers.enumerated() {
            try Task.checkCancellation()
            if let representation = representation(for: provider) {
                do { files.append(try await receive(provider, representation: representation, root: root)) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    try Task.checkCancellation()
                    failures.append(Failure(index: index, reason: .unreadable))
                }
            } else { failures.append(Failure(index: index, reason: .unsupported)) }
            didPrepare?(index + 1, providers.count)
        }
        try Task.checkCancellation()
        completed = true
        return Batch(files: files, failures: failures)
    }

    /// Removes only uPic-owned temporary roots, never the dragged originals.
    public static func cleanUp(_ batch: Batch) { SharedFiles.cleanUp(batch.files) }

    private enum Representation {
        case fileURL
        case bytes(String)
    }

    static func isPluginPackageProvider(_ provider: NSItemProvider) -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.upicPluginIdentifier) {
            return true
        }
        guard representation(for: provider) != nil else { return false }
        if let suggestedName = provider.suggestedName,
           URL(fileURLWithPath: suggestedName).pathExtension.lowercased() == PluginPackageFormat.fileExtension {
            return true
        }
        return false
    }

    private static func representation(for provider: NSItemProvider) -> Representation? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return .fileURL }
        if provider.hasItemConformingToTypeIdentifier(UTType.upicPluginIdentifier) {
            return .bytes(UTType.upicPluginIdentifier)
        }
        let hasWebURL = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        let candidates = provider.registeredTypeIdentifiers.compactMap { identifier -> UTType? in
            guard let type = UTType(identifier), type.conforms(to: .data),
                  !type.conforms(to: .url), !type.conforms(to: .directory),
                  // Browser link providers may advertise a title/plain-text
                  // alternative. It is not an uploaded document representation.
                  !(hasWebURL && (type.conforms(to: .text) || type == .data)) else { return nil }
            return type
        }
        // Prefer concrete media to an abstract image/data representation. Keep
        // the provider's preference order among equally specific formats; never
        // request an implicit JPEG conversion when HEIC or PNG is available.
        let media = candidates.filter { $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .audio) }
        let type = media.first { $0.preferredFilenameExtension != nil }
            ?? media.first ?? candidates.first { $0 != .data } ?? candidates.first
        return type.map { .bytes($0.identifier) }
    }

    private static func receive(_ provider: NSItemProvider, representation: Representation, root: URL) async throws -> URL {
        let suggestedName: String?
        if case .bytes(let type) = representation, type == UTType.upicPluginIdentifier {
            if let existing = provider.suggestedName,
               URL(fileURLWithPath: existing).pathExtension.lowercased() == PluginPackageFormat.fileExtension {
                suggestedName = existing
            } else if let existing = provider.suggestedName,
                      !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                suggestedName = "\(existing).\(PluginPackageFormat.fileExtension)"
            } else {
                suggestedName = "plugin.\(PluginPackageFormat.fileExtension)"
            }
        } else {
            suggestedName = provider.suggestedName
        }
        switch representation {
        case .fileURL:
            return try await request { request in
                let completion: @Sendable (URL?, (any Error)?) -> Void = { source, error in
                    request.receive {
                        if let error { throw error }
                        guard let source else { throw ReceiveError.unavailable }
                        return try SharedFileCopy.copy(source, to: root, suggestedName: suggestedName,
                            type: UTType.fileURL.identifier, prefersSourceName: true,
                            checkCancellation: request.checkCancellation)
                    }
                }
                if provider.canLoadObject(ofClass: NSURL.self) {
                    request.setProgress(provider.loadObject(ofClass: NSURL.self) { item, error in
                        completion(item as? URL, error)
                    })
                } else {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, error in
                        let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                        completion(url, error)
                    }
                }
            }
        case .bytes(let type):
            do {
                return try await request { request in
                    request.setProgress(provider.loadFileRepresentation(forTypeIdentifier: type) { source, error in
                        request.receive {
                            guard error == nil, let source else { throw ReceiveError.unavailable }
                            // A copy error is not a coercion error. Do not use a
                            // fallback to bypass rejected folders or symlinks.
                            return try SharedFileCopy.copy(source, to: root, suggestedName: suggestedName,
                                type: type, prefersSourceName: false, checkCancellation: request.checkCancellation)
                        }
                    })
                }
            } catch ReceiveError.unavailable {
                try Task.checkCancellation()
                // Some UIKit providers vend bytes but no file representation.
                // Only ask for the same selected type; no UIImage decoding or
                // re-encoding, and no remote URL fallback.
                return try await request { request in
                    request.setProgress(provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                        request.receive {
                            if let error { throw error }
                            guard let data else { throw ReceiveError.unavailable }
                            return try SharedFileCopy.write(data, to: root, suggestedName: suggestedName,
                                                           type: type, checkCancellation: request.checkCancellation)
                        }
                    })
                }
            }
        }
    }

    private enum ReceiveError: Error { case unavailable }

    private static func request(_ start: (SharedFileRequest) -> Void) async throws -> URL {
        let request = SharedFileRequest()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard request.begin(continuation) else { return }
                start(request)
            }
        } onCancel: { request.cancel() }
    }
}

/// Coordinates app-wide iOS drag-and-drop across all tabs while preserving the
/// destination captured at drop time and keeping plugin drops and modal sheets
/// strictly isolated from file uploads.
@MainActor @Observable
final class IOSAppDropCoordinator {
    var targetedIntent: IOSDropFiles.DropIntent?
    private(set) var isPreparing = false
    private(set) var preparedCount = 0
    private(set) var totalCount = 0
    private(set) var destinationName: String?
    private(set) var activeSelection: UploadSelection?
    var isUploadInputBusy = false

    @ObservationIgnored var pluginInboxDirectory: URL?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var activeSessionID: ObjectIdentifier?

    func canAccept(
        intent: IOSDropFiles.DropIntent,
        model: AppModel,
        hasBlockingModal: Bool
    ) -> Bool {
        IOSDropFiles.canAccept(
            intent: intent,
            targetIsReady: model.canUploadToSelectedDestination,
            isBusy: isPreparing || isUploadInputBusy || model.isPreparingFileSelection,
            hasBlockingModal: hasBlockingModal
        )
    }

    @discardableResult
    func updateTarget(
        providers: [NSItemProvider],
        model: AppModel,
        hasBlockingModal: Bool,
        sessionID: ObjectIdentifier? = nil
    ) -> Bool {
        let intent = IOSDropFiles.classify(providers)
        if canAccept(intent: intent, model: model, hasBlockingModal: hasBlockingModal) {
            activeSessionID = sessionID
            targetedIntent = intent
            return true
        }
        if sessionID == nil || activeSessionID == nil || activeSessionID == sessionID {
            activeSessionID = nil
            targetedIntent = nil
        }
        return false
    }

    func clearTarget(sessionID: ObjectIdentifier? = nil) {
        guard sessionID == nil || activeSessionID == nil || activeSessionID == sessionID else {
            return
        }
        activeSessionID = nil
        targetedIntent = nil
    }

    /// Clears only transient drag-hover state when the scene leaves active foreground.
    /// In-flight post-drop preparation continues unaffected.
    func handleSceneDeactivated() {
        clearTarget()
    }

    @discardableResult
    func performDrop(
        providers: [NSItemProvider],
        model: AppModel,
        hasBlockingModal: Bool,
        switchToUpload: @escaping @MainActor () -> Void
    ) -> Bool {
        clearTarget()
        let intent = IOSDropFiles.classify(providers)
        guard canAccept(intent: intent, model: model, hasBlockingModal: hasBlockingModal) else {
            return false
        }
        let capturedSelection = model.captureUploadSelection()
        if intent != .pluginInstall, capturedSelection == nil {
            return false
        }
        if intent != .pluginInstall {
            switchToUpload()
        }
        let revision = UUID()
        self.revision = revision
        activeSelection = intent == .pluginInstall ? nil : capturedSelection
        destinationName = intent == .pluginInstall ? nil : capturedSelection?.destination.name
        preparedCount = 0
        totalCount = providers.count
        isPreparing = true
        let inboxDirectory = pluginInboxDirectory
        preparationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.revision == revision {
                    self.preparationTask = nil
                    self.isPreparing = false
                    self.activeSelection = nil
                    self.destinationName = nil
                }
            }
            let authorizedSelection: UploadSelection?
            if let selection = capturedSelection, intent != .pluginInstall {
                guard await model.authorizeFilePreparation(selection), !Task.isCancelled,
                      self.revision == revision else { return }
                authorizedSelection = selection
            } else {
                authorizedSelection = nil
            }
            do {
                let batch = try await IOSDropFiles.receive(providers) { [weak self] prepared, _ in
                    guard let self, self.revision == revision else { return }
                    self.preparedCount = prepared
                }
                defer { IOSDropFiles.cleanUp(batch) }
                try Task.checkCancellation()
                guard self.revision == revision else { return }
                if let selection = authorizedSelection, model.snapshotGeneration != selection.generation {
                    return
                }
                guard !batch.files.isEmpty else {
                    model.error = L10n.tr("无法读取拖入的文件，请重新拖入或使用选择文件。")
                    return
                }
                let (pluginFiles, uploadFiles) = IOSDropFiles.partitionReceivedFiles(batch.files)
                var stagedPluginCount = 0
                for pluginFile in pluginFiles {
                    if let staged = try? IOSDropFiles.stagePluginPackageForInstall(pluginFile, inboxDirectory: inboxDirectory) {
                        if model.requestExternalPluginInstall(staged) != nil {
                            stagedPluginCount += 1
                        } else {
                            try? FileManager.default.removeItem(at: staged)
                        }
                    }
                }
                if !uploadFiles.isEmpty {
                    let uploadSelection: UploadSelection?
                    if let authorizedSelection {
                        uploadSelection = authorizedSelection
                    } else if let fallback = capturedSelection,
                              await model.authorizeFilePreparation(fallback),
                              !Task.isCancelled, self.revision == revision,
                              model.snapshotGeneration == fallback.generation {
                        switchToUpload()
                        uploadSelection = fallback
                    } else {
                        uploadSelection = nil
                    }
                    guard let selection = uploadSelection else {
                        if stagedPluginCount == 0 && !Task.isCancelled && self.revision == revision {
                            model.error = L10n.tr("请先选择一个就绪的上传目标。")
                        }
                        return
                    }
                    let jobs = await model.upload(uploadFiles, to: selection.destination, expectedGeneration: selection.generation)
                    if !jobs.isEmpty, !batch.failures.isEmpty, !Task.isCancelled,
                       model.snapshotGeneration == selection.generation {
                        model.uploadNotice = batch.failures.count == 1
                            ? L10n.tr("有 1 个文件无法读取，其余文件已加入上传队列。")
                            : L10n.tr("有 \(batch.failures.count) 个文件无法读取，其余文件已加入上传队列。")
                    }
                } else if stagedPluginCount == 0 {
                    model.error = L10n.tr("无法读取拖入的文件，请重新拖入或使用选择文件。")
                }
            } catch is CancellationError {
                // An intentional cancellation has no alert and no retained files.
            } catch {
                if !Task.isCancelled,
                   authorizedSelection == nil || model.snapshotGeneration == authorizedSelection?.generation {
                    model.error = L10n.tr("无法读取拖入的文件，请重新拖入或使用选择文件。")
                }
            }
        }
        return true
    }

    func waitForCurrentDrop() async {
        await preparationTask?.value
    }

    func cancel() {
        revision = UUID()
        preparationTask?.cancel()
        preparationTask = nil
        isPreparing = false
        activeSelection = nil
        destinationName = nil
        clearTarget()
    }

    func handleDestinationsChanged(_ destinations: [Destination], model: AppModel) {
        if let selection = activeSelection,
           !destinations.contains(where: { $0.id == selection.destination.id && $0.revision == selection.destination.revision }) {
            cancel()
            model.uploadNotice = L10n.tr("上传目标已更改，请重新拖入文件。")
        }
    }

    func handleSnapshotGenerationChanged() {
        cancel()
    }
}
