#if os(iOS)
import Foundation
import WidgetKit

enum UPicWidgetKinds {
    static let recentUploads = "com.svend.uPic.ios.widgets.recentUploads"
    static let uploadClipboardControl = "com.svend.uPic.ios.widgets.control.clipboard"
    static let uploadScreenshotControl = "com.svend.uPic.ios.widgets.control.screenshot"
}

/// Lightweight, SwiftData-free snapshot persisted inside the shared App Group so
/// `uPic-iOS-Widgets` renders recent uploads and thumbnails cleanly within
/// WidgetKit's 30 MB memory limit. Never stores credentials or secrets.
struct UPicWidgetSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    struct Item: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        let filename: String
        let destinationName: String
        let pluginID: String
        let mimeType: String
        let byteCount: Int64
        let rawURL: String
        let formattedLink: String
        let thumbnailFilename: String?
        let createdAt: Date

        var isImage: Bool {
            mimeType.lowercased().hasPrefix("image/")
        }

        var isVideo: Bool {
            mimeType.lowercased().hasPrefix("video/")
        }

        var symbolName: String {
            if isImage { return "photo.fill" }
            if isVideo { return "film.fill" }
            let lower = mimeType.lowercased()
            if lower.hasPrefix("audio/") { return "waveform" }
            if lower.contains("pdf") { return "doc.richtext.fill" }
            if lower.contains("zip") || lower.contains("archive") || lower.contains("gzip") {
                return "archivebox.fill"
            }
            return "doc.fill"
        }
    }

    let schemaVersion: Int
    let updatedAt: Date
    let defaultDestinationName: String?
    let outputFormatCode: String
    let totalUploadCount: Int
    let recentItems: [Item]

    init(schemaVersion: Int = Self.currentSchemaVersion,
         updatedAt: Date = .now,
         defaultDestinationName: String?,
         outputFormatCode: String,
         totalUploadCount: Int,
         recentItems: [Item]) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.defaultDestinationName = defaultDestinationName
        self.outputFormatCode = outputFormatCode
        self.totalUploadCount = totalUploadCount
        self.recentItems = recentItems
    }

    static var empty: UPicWidgetSnapshot {
        UPicWidgetSnapshot(
            updatedAt: .now,
            defaultDestinationName: nil,
            outputFormatCode: "URL",
            totalUploadCount: 0,
            recentItems: []
        )
    }

    fileprivate var withoutTimestamp: UPicWidgetSnapshot {
        UPicWidgetSnapshot(
            schemaVersion: schemaVersion,
            updatedAt: Date(timeIntervalSince1970: 0),
            defaultDestinationName: defaultDestinationName,
            outputFormatCode: outputFormatCode,
            totalUploadCount: totalUploadCount,
            recentItems: recentItems
        )
    }
}

struct UPicWidgetCopyFeedback: Codable, Equatable, Sendable {
    let itemID: UUID
    let copiedAt: Date
}

enum UPicWidgetSnapshotStore {
    static let appGroupID = "group.svend.uPic"
    static let directoryName = "WidgetSnapshot"
    static let snapshotFilename = "recent-uploads-v1.json"
    static let copyFeedbackFilename = "last-copied-v1.json"
    static let thumbnailsDirectoryName = "Thumbnails"
    static let maxItems = 6
    static let maxSnapshotBytes = 256 * 1024
    static let maxThumbnailBytes = 128 * 1024

    static func containerDirectory() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    static func thumbnailsDirectory() -> URL? {
        containerDirectory()?.appendingPathComponent(thumbnailsDirectoryName, isDirectory: true)
    }

    static func loadSnapshot() -> UPicWidgetSnapshot? {
        guard let directory = containerDirectory() else { return nil }
        let fileURL = directory.appendingPathComponent(snapshotFilename)
        guard let data = readSafeRegularFile(at: fileURL, maxBytes: maxSnapshotBytes) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(UPicWidgetSnapshot.self, from: data),
              snapshot.schemaVersion == UPicWidgetSnapshot.currentSchemaVersion else {
            return nil
        }
        return snapshot
    }

    static func saveSnapshot(
        _ snapshot: UPicWidgetSnapshot,
        thumbnails: [String: Data],
        forceReload: Bool = false
    ) {
        guard let directory = containerDirectory(),
              let thumbsDir = thumbnailsDirectory() else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: thumbsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

            let validNames = Set(snapshot.recentItems.compactMap(\.thumbnailFilename).filter(isSafeFilename))
            var thumbnailsChanged = false
            for (name, bytes) in thumbnails where validNames.contains(name) && !bytes.isEmpty && bytes.count <= maxThumbnailBytes {
                let target = thumbsDir.appendingPathComponent(name)
                if readSafeRegularFile(at: target, maxBytes: maxThumbnailBytes) != bytes {
                    try bytes.write(to: target, options: .atomic)
                    thumbnailsChanged = true
                }
            }

            if let existing = try? fm.contentsOfDirectory(at: thumbsDir, includingPropertiesForKeys: nil) {
                for url in existing where !validNames.contains(url.lastPathComponent) {
                    try? fm.removeItem(at: url)
                }
            }

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]

            let existingSnapshot = loadSnapshot()
            let payloadChanged: Bool
            if let existingSnapshot,
               let existingSemanticData = try? encoder.encode(existingSnapshot.withoutTimestamp),
               let newSemanticData = try? encoder.encode(snapshot.withoutTimestamp) {
                payloadChanged = existingSemanticData != newSemanticData
            } else {
                payloadChanged = true
            }

            if payloadChanged || thumbnailsChanged {
                let data = try encoder.encode(snapshot)
                guard data.count <= maxSnapshotBytes else { return }
                try data.write(to: directory.appendingPathComponent(snapshotFilename), options: .atomic)
            }

            if payloadChanged || thumbnailsChanged || forceReload {
                WidgetCenter.shared.reloadTimelines(ofKind: UPicWidgetKinds.recentUploads)
            }
        } catch {
            // Widget snapshot refresh is best-effort and must never interrupt uploads.
        }
    }

    static func clearSnapshot() {
        saveSnapshot(.empty, thumbnails: [:])
    }

    static func thumbnailURL(for filename: String) -> URL? {
        guard isSafeFilename(filename),
              let thumbsDir = thumbnailsDirectory() else { return nil }
        let candidate = thumbsDir.appendingPathComponent(filename)
        guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= maxThumbnailBytes else {
            return nil
        }
        return candidate
    }

    static func recordCopied(itemID: UUID, now: Date = .now) {
        guard let directory = containerDirectory() else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(UPicWidgetCopyFeedback(itemID: itemID, copiedAt: now))
            try data.write(to: directory.appendingPathComponent(copyFeedbackFilename), options: .atomic)
        } catch {
            // Non-fatal UI polish.
        }
    }

    static func recentCopyFeedback(within seconds: TimeInterval = 4, now: Date = .now) -> UPicWidgetCopyFeedback? {
        guard let directory = containerDirectory() else { return nil }
        let fileURL = directory.appendingPathComponent(copyFeedbackFilename)
        guard let data = readSafeRegularFile(at: fileURL, maxBytes: 4096) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let feedback = try? decoder.decode(UPicWidgetCopyFeedback.self, from: data) else { return nil }
        let age = now.timeIntervalSince(feedback.copiedAt)
        guard age >= -5, age <= seconds else { return nil }
        return feedback
    }

    static func isSafeFilename(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
            && name.utf8.count <= 128
    }

    private static func readSafeRegularFile(at url: URL, maxBytes: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= maxBytes else {
            return nil
        }
        return try? Data(contentsOf: url)
    }
}
#endif
