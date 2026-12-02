import Foundation
import UniformTypeIdentifiers

/// Receives file and media representations from an external drag session.
///
/// This component only prepares private local copies. The caller captures its
/// upload selection before awaiting, authorizes through AppModel, and passes
/// that same selection to the normal upload queue. It never fetches a web URL.
@MainActor public enum IOSDropFiles {
    /// Use with SwiftUI `onDrop(of:isTargeted:perform:)`. A broad data type lets
    /// Files provide arbitrary documents; `canReceive` then rejects URL-only
    /// providers rather than treating their serialized URL as a file.
    public static let acceptedTypeIdentifiers = [
        UTType.fileURL.identifier, UTType.image.identifier, UTType.movie.identifier,
        UTType.audio.identifier, UTType.data.identifier
    ]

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

    /// This is a synchronous preflight only; it makes no provider requests.
    public static func canReceive(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { representation(for: $0) != nil }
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

    private static func representation(for provider: NSItemProvider) -> Representation? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return .fileURL }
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
        let suggestedName = provider.suggestedName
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
