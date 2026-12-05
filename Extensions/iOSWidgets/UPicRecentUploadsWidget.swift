import AppIntents
import ImageIO
import SwiftUI
import UIKit
import WidgetKit

struct UPicRecentUploadsEntry: TimelineEntry {
    let date: Date
    let snapshot: UPicWidgetSnapshot
    let copiedItemID: UUID?
    let thumbnails: [UUID: CGImage]
}

struct UPicRecentUploadsProvider: TimelineProvider {
    func placeholder(in context: Context) -> UPicRecentUploadsEntry {
        UPicRecentUploadsEntry(date: .now, snapshot: Self.sampleSnapshot, copiedItemID: nil, thumbnails: [:])
    }

    func getSnapshot(in context: Context, completion: @escaping (UPicRecentUploadsEntry) -> Void) {
        if context.isPreview {
            completion(UPicRecentUploadsEntry(date: .now, snapshot: Self.sampleSnapshot, copiedItemID: nil, thumbnails: [:]))
            return
        }
        let snapshot = UPicWidgetSnapshotStore.loadSnapshot() ?? .empty
        let copiedID = UPicWidgetSnapshotStore.recentCopyFeedback()?.itemID
        let thumbnails = Self.decodeThumbnails(for: snapshot, maxItems: Self.maxVisibleItems(for: context.family))
        completion(UPicRecentUploadsEntry(date: .now, snapshot: snapshot, copiedItemID: copiedID, thumbnails: thumbnails))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UPicRecentUploadsEntry>) -> Void) {
        let now = Date.now
        let snapshot = UPicWidgetSnapshotStore.loadSnapshot() ?? .empty
        let feedback = UPicWidgetSnapshotStore.recentCopyFeedback(within: 4, now: now)
        let thumbnails = Self.decodeThumbnails(for: snapshot, maxItems: Self.maxVisibleItems(for: context.family))
        var entries: [UPicRecentUploadsEntry] = [
            UPicRecentUploadsEntry(date: now, snapshot: snapshot, copiedItemID: feedback?.itemID, thumbnails: thumbnails)
        ]
        if let feedback {
            let clearAt = max(now.addingTimeInterval(1), feedback.copiedAt.addingTimeInterval(4))
            entries.append(UPicRecentUploadsEntry(date: clearAt, snapshot: snapshot, copiedItemID: nil, thumbnails: thumbnails))
        }
        completion(Timeline(entries: entries, policy: .never))
    }

    private static func maxVisibleItems(for family: WidgetFamily) -> Int {
        switch family {
        case .systemSmall: 1
        default: 3
        }
    }

    private static func decodeThumbnails(for snapshot: UPicWidgetSnapshot, maxItems: Int) -> [UUID: CGImage] {
        var decoded: [UUID: CGImage] = [:]
        for item in snapshot.recentItems.prefix(maxItems) {
            guard let filename = item.thumbnailFilename,
                  let url = UPicWidgetSnapshotStore.thumbnailURL(for: filename),
                  let image = decodeBoundedThumbnail(at: url, maxPixelSize: 160) else {
                continue
            }
            decoded[item.id] = image
        }
        return decoded
    }

    private static func decodeBoundedThumbnail(at url: URL, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }

    private static var sampleSnapshot: UPicWidgetSnapshot {
        let now = Date.now
        return UPicWidgetSnapshot(
            updatedAt: now,
            defaultDestinationName: "Cloudflare R2",
            outputFormatCode: "MD",
            totalUploadCount: 24,
            recentItems: [
                UPicWidgetSnapshot.Item(
                    id: UUID(),
                    filename: "architecture-diagram.png",
                    destinationName: "Cloudflare R2",
                    pluginID: "app.upic.s3",
                    mimeType: "image/png",
                    byteCount: 245_760,
                    rawURL: "https://cdn.example.com/architecture-diagram.png",
                    formattedLink: "![architecture-diagram.png](<https://cdn.example.com/architecture-diagram.png>)",
                    thumbnailFilename: nil,
                    createdAt: now.addingTimeInterval(-120)
                ),
                UPicWidgetSnapshot.Item(
                    id: UUID(),
                    filename: "release-notes-banner.webp",
                    destinationName: "Cloudflare R2",
                    pluginID: "app.upic.s3",
                    mimeType: "image/webp",
                    byteCount: 98_304,
                    rawURL: "https://cdn.example.com/release-notes-banner.webp",
                    formattedLink: "![release-notes-banner.webp](<https://cdn.example.com/release-notes-banner.webp>)",
                    thumbnailFilename: nil,
                    createdAt: now.addingTimeInterval(-1800)
                ),
                UPicWidgetSnapshot.Item(
                    id: UUID(),
                    filename: "demo-capture.jpg",
                    destinationName: "Alibaba Cloud OSS",
                    pluginID: "app.upic.oss",
                    mimeType: "image/jpeg",
                    byteCount: 412_000,
                    rawURL: "https://cdn.example.com/demo-capture.jpg",
                    formattedLink: "![demo-capture.jpg](<https://cdn.example.com/demo-capture.jpg>)",
                    thumbnailFilename: nil,
                    createdAt: now.addingTimeInterval(-7200)
                )
            ]
        )
    }
}

struct UPicRecentUploadsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: UPicWidgetKinds.recentUploads, provider: UPicRecentUploadsProvider()) { entry in
            UPicRecentUploadsWidgetView(entry: entry)
        }
        .configurationDisplayName("Recent Uploads")
        .description("View recent uPic uploads and tap any item to copy its formatted link.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private enum UPicWidgetPalette {
    static let brandSky = Color(red: 0.16, green: 0.72, blue: 1.0)
    static let brandAzure = Color(red: 0.04, green: 0.49, blue: 1.0)
    static let brandGradient = LinearGradient(
        colors: [brandSky, brandAzure],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

private struct UPicRecentUploadsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: UPicRecentUploadsEntry

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            default:
                mediumView
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "icloud.and.arrow.up.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(UPicWidgetPalette.brandGradient)
                Text("uPic")
                    .font(.caption.weight(.bold))
                Spacer(minLength: 4)
                FormatBadge(code: entry.snapshot.outputFormatCode)
            }

            if let latest = entry.snapshot.recentItems.first {
                let isCopied = entry.copiedItemID == latest.id
                HStack(spacing: 8) {
                    WidgetThumbnailView(item: latest, thumbnail: entry.thumbnails[latest.id], size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(latest.filename)
                            .font(.caption.weight(.semibold))
                            .lineLimit(2)
                        Text(latest.destinationName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                Button(intent: CopyRecentUploadLinkIntent(itemID: latest.id, formattedLink: latest.formattedLink)) {
                    HStack(spacing: 5) {
                        Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc.fill")
                            .font(.caption2.weight(.semibold))
                        Text(LocalizedStringKey(isCopied ? "Copied" : "Copy Link"))
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(isCopied ? Color.green : Color.white)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isCopied ? AnyShapeStyle(Color.green.opacity(0.18)) : AnyShapeStyle(UPicWidgetPalette.brandGradient))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.borderless)
                .invalidatableContent()
            } else {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text("No Uploads Yet")
                        .font(.subheadline.weight(.semibold))
                    Text("Upload files in uPic to copy links here.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 0)
            }
        }
        .widgetURL(URL(string: "upic://open"))
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "icloud.and.arrow.up.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(UPicWidgetPalette.brandGradient)
                Text("Recent Uploads")
                    .font(.caption.weight(.bold))
                Spacer(minLength: 6)
                if let destination = entry.snapshot.defaultDestinationName, !destination.isEmpty {
                    Text(destination)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                FormatBadge(code: entry.snapshot.outputFormatCode)
            }

            if entry.snapshot.recentItems.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(UPicWidgetPalette.brandAzure.opacity(0.12))
                            .frame(width: 44, height: 44)
                        Image(systemName: "arrow.up.doc.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(UPicWidgetPalette.brandGradient)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("No Uploads Yet")
                            .font(.subheadline.weight(.semibold))
                        Text("Tap to open uPic and upload your first image or file.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            } else {
                VStack(spacing: 6) {
                    ForEach(entry.snapshot.recentItems.prefix(3)) { item in
                        let isCopied = entry.copiedItemID == item.id
                        Button(intent: CopyRecentUploadLinkIntent(itemID: item.id, formattedLink: item.formattedLink)) {
                            HStack(spacing: 9) {
                                WidgetThumbnailView(item: item, thumbnail: entry.thumbnails[item.id], size: 32)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.filename)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        Text(item.destinationName)
                                            .lineLimit(1)
                                        Text("·")
                                        Text(item.createdAt, style: .relative)
                                            .lineLimit(1)
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                HStack(spacing: 3) {
                                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 10, weight: .semibold))
                                    if isCopied {
                                        Text("Copied")
                                            .font(.caption2.weight(.semibold))
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .foregroundStyle(isCopied ? Color.green : UPicWidgetPalette.brandAzure)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(isCopied ? Color.green.opacity(0.16) : UPicWidgetPalette.brandAzure.opacity(0.12))
                                )
                                .invalidatableContent()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .widgetURL(URL(string: "upic://history"))
    }
}

private struct FormatBadge: View {
    let code: String

    var body: some View {
        Group {
            if code == "TPL" || code == "CUSTOM" {
                Text("Custom")
            } else {
                Text(verbatim: code)
            }
        }
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(UPicWidgetPalette.brandAzure)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(UPicWidgetPalette.brandAzure.opacity(0.14))
            )
    }
}

private struct WidgetThumbnailView: View {
    let item: UPicWidgetSnapshot.Item
    let thumbnail: CGImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(UPicWidgetPalette.brandAzure.opacity(0.12))
                    Image(systemName: item.symbolName)
                        .font(.system(size: size * 0.44, weight: .semibold))
                        .foregroundStyle(UPicWidgetPalette.brandAzure)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}
