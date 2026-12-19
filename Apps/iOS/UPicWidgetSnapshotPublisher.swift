#if os(iOS)
import Foundation
import ImageIO
import UniformTypeIdentifiers
import UPicData
import UPicDomain
import UPicUI

/// Publishes a compact JSON snapshot + tiny JPEG thumbnails from `AppModel` into
/// the shared App Group so the Home Screen Widget never loads SwiftData.
/// Safe for use in both the main iOS app and the iOS Share Extension.
@MainActor final class UPicWidgetSnapshotPublisher {
    static let shared = UPicWidgetSnapshotPublisher()

    private struct Fingerprint: Equatable {
        let generation: UUID
        let defaultDestinationName: String?
        let outputFormat: OutputFormat
        let outputTemplate: String
        let totalCount: Int
        let itemTokens: [ItemToken]

        struct ItemToken: Equatable {
            let id: UUID
            let updatedAt: Date
            let formattedLink: String
            let thumbnailName: String?
        }
    }

    private struct ThumbnailSignature: Equatable, Sendable {
        let generation: UUID
        let updatedAt: Date
        let sourceThumbName: String
    }

    private var lastFingerprint: Fingerprint?
    private var publishedThumbnailSignatures: [String: ThumbnailSignature] = [:]
    private var publishTask: Task<Void, Never>?
    private var publishTaskToken: UUID?

    private init() {}

    func publish(from model: AppModel, force: Bool = false) {
        guard let generation = model.snapshotGeneration else { return }
        publish(from: model, generation: generation, force: force)
    }

    private func publish(from model: AppModel, generation: UUID, force: Bool) {
        let snapshot = model.snapshot
        let defaultDestinationName = snapshot.destinations
            .first(where: { $0.id == snapshot.preferences.defaultDestinationID })?.name
            ?? snapshot.destinations.first?.name
        let recentRecords = Array(snapshot.records.prefix(UPicWidgetSnapshotStore.maxItems))
        let format = snapshot.preferences.outputFormat
        let template = snapshot.preferences.outputTemplate
        let encodeURLPath = snapshot.preferences.encodeURLPath
        let destinationSuffixByID = Dictionary(
            uniqueKeysWithValues: snapshot.destinations.map { ($0.id, $0.urlSuffix) }
        )

        let formattedPairs: [(record: UploadRecord, link: String)] = recentRecords.map { record in
            let suffix = destinationSuffixByID[record.destinationID] ?? ""
            let rendered = format.render(
                url: record.url,
                filename: record.filename,
                template: template,
                encodeURLPath: encodeURLPath,
                urlSuffix: suffix
            )
            return (record, rendered)
        }

        let fingerprint = Fingerprint(
            generation: generation,
            defaultDestinationName: defaultDestinationName,
            outputFormat: format,
            outputTemplate: template,
            totalCount: snapshot.records.count,
            itemTokens: formattedPairs.map {
                Fingerprint.ItemToken(
                    id: $0.record.id,
                    updatedAt: $0.record.updatedAt,
                    formattedLink: $0.link,
                    thumbnailName: $0.record.thumbnailName
                )
            }
        )
        if !force, fingerprint == lastFingerprint { return }
        lastFingerprint = fingerprint

        let store = model.store
        let formatCode: String = switch format {
        case .url: "URL"
        case .markdown: "MD"
        case .html: "HTML"
        case .custom: "TPL"
        }

        let previous = publishTask
        previous?.cancel()
        let token = UUID()
        publishTaskToken = token
        let task = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            guard !Task.isCancelled else {
                await MainActor.run { [weak self] in
                    guard let self, self.publishTaskToken == token else { return }
                    self.publishTask = nil
                    self.lastFingerprint = nil
                }
                return
            }
            let cachedSignatures = await MainActor.run { [weak self] in
                self?.publishedThumbnailSignatures ?? [:]
            }
            let nextSignatures = await Self.writeSnapshot(
                records: formattedPairs,
                totalCount: snapshot.records.count,
                defaultDestinationName: defaultDestinationName,
                outputFormatCode: formatCode,
                store: store,
                generation: generation,
                cachedSignatures: cachedSignatures,
                forceReload: force
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let nextSignatures {
                    self.publishedThumbnailSignatures = nextSignatures
                } else if self.publishTaskToken == token {
                    self.lastFingerprint = nil
                }
                if self.publishTaskToken == token {
                    self.publishTask = nil
                }
            }
        }
        publishTask = task
    }

    func publishAndWait(from model: AppModel, force: Bool = false) async {
        guard let generation = model.snapshotGeneration else { return }
        publish(from: model, generation: generation, force: force)
        if let task = publishTask {
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        }
    }

    func cancelPending() {
        let hadPending = publishTask != nil
        publishTask?.cancel()
        publishTask = nil
        publishTaskToken = nil
        if hadPending {
            lastFingerprint = nil
        }
    }

    private nonisolated static func writeSnapshot(
        records: [(record: UploadRecord, link: String)],
        totalCount: Int,
        defaultDestinationName: String?,
        outputFormatCode: String,
        store: LibraryStore,
        generation: UUID,
        cachedSignatures: [String: ThumbnailSignature],
        forceReload: Bool
    ) async -> [String: ThumbnailSignature]? {
        guard !Task.isCancelled else { return nil }
        var items: [UPicWidgetSnapshot.Item] = []
        var thumbnails: [String: Data] = [:]
        var nextSignatures: [String: ThumbnailSignature] = [:]

        for entry in records {
            guard !Task.isCancelled else { return nil }
            let record = entry.record
            var widgetThumbName: String?
            if let sourceThumbName = record.thumbnailName {
                let candidateName = "\(record.id.uuidString.lowercased()).jpg"
                let signature = ThumbnailSignature(
                    generation: generation,
                    updatedAt: record.updatedAt,
                    sourceThumbName: sourceThumbName
                )
                if canReuseExistingThumbnail(
                    named: candidateName,
                    signature: signature,
                    cachedSignatures: cachedSignatures,
                    store: store
                ) {
                    widgetThumbName = candidateName
                    nextSignatures[candidateName] = signature
                } else if let rawBytes = await loadThumbnailBytes(for: record, named: sourceThumbName, store: store, generation: generation),
                          let compactJPEG = downsampleToJPEG(rawBytes, maxPixelSize: 160) {
                    widgetThumbName = candidateName
                    thumbnails[candidateName] = compactJPEG
                    nextSignatures[candidateName] = signature
                }
            }

            items.append(UPicWidgetSnapshot.Item(
                id: record.id,
                filename: record.filename,
                destinationName: record.destinationName,
                pluginID: record.pluginID,
                mimeType: record.mimeType,
                byteCount: record.byteCount,
                rawURL: record.url,
                formattedLink: entry.link,
                thumbnailFilename: widgetThumbName,
                createdAt: record.createdAt
            ))
        }

        guard !Task.isCancelled else { return nil }
        let widgetSnapshot = UPicWidgetSnapshot(
            updatedAt: .now,
            defaultDestinationName: defaultDestinationName,
            outputFormatCode: outputFormatCode,
            totalUploadCount: totalCount,
            recentItems: items
        )
        UPicWidgetSnapshotStore.saveSnapshot(
            widgetSnapshot,
            thumbnails: thumbnails,
            forceReload: forceReload
        )
        return nextSignatures
    }

    private nonisolated static func canReuseExistingThumbnail(
        named candidateName: String,
        signature: ThumbnailSignature,
        cachedSignatures: [String: ThumbnailSignature],
        store: LibraryStore
    ) -> Bool {
        guard let existingURL = UPicWidgetSnapshotStore.thumbnailURL(for: candidateName) else {
            return false
        }
        if let cached = cachedSignatures[candidateName] {
            return cached == signature
        }
        guard let widgetMtime = (try? existingURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else {
            return false
        }
        if let sourceURL = try? store.thumbnailURL(named: signature.sourceThumbName, expectedGeneration: signature.generation),
           let sourceMtime = (try? sourceURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           sourceMtime > widgetMtime {
            return false
        }
        if signature.updatedAt.timeIntervalSince(widgetMtime) > 1.0 {
            return false
        }
        return true
    }

    private nonisolated static func loadThumbnailBytes(
        for record: UploadRecord,
        named name: String,
        store: LibraryStore,
        generation: UUID
    ) async -> Data? {
        if let url = try? store.thumbnailURL(named: name, expectedGeneration: generation),
           let data = try? Data(contentsOf: url), !data.isEmpty {
            return data
        }
        return try? await store.thumbnailData(for: record, expectedGeneration: generation)
    }

    private nonisolated static func downsampleToJPEG(_ data: Data, maxPixelSize: Int) -> Data? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.72
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
#endif
