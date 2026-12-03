import Foundation
import UPicLocalization

/// Single canonical ordering for official plugins and third-party/community
/// plugins across plugin management lists, review queues, and storage service
/// pickers on macOS and iOS.
public enum PluginDisplayOrder {
    /// Canonical order matching the official uPic website and plugin registry.
    public static let officialIDs: [String] = [
        "app.upic.s3",
        "app.upic.oss",
        "app.upic.cos",
        "app.upic.qiniu",
        "app.upic.github",
        "app.upic.imgur",
        "app.upic.lsky",
        "app.upic.see",
        "app.upic.webdav",
        "app.upic.custom-http",
    ]

    private static let officialRanks: [String: Int] = Dictionary(
        uniqueKeysWithValues: officialIDs.enumerated().map { ($0.element, $0.offset) }
    )

    public static func officialRank(for pluginID: String) -> Int? {
        officialRanks[pluginID]
    }

    public static func isOfficial(_ pluginID: String) -> Bool {
        officialRanks[pluginID] != nil
    }

    /// Official plugins come first in `officialIDs` order; all other plugins
    /// follow sorted by localized display name (`localizedStandardCompare`),
    /// tie-breaking by `manifest.id` and descending version.
    public static func areInIncreasingOrder(
        _ lhs: PluginPackage,
        _ rhs: PluginPackage,
        preferredLanguages: [String] = [L10n.language]
    ) -> Bool {
        areInIncreasingOrder(
            lhsID: lhs.manifest.id,
            lhsDisplayName: lhs.localizedManifest(preferredLanguages: preferredLanguages).name,
            lhsVersion: lhs.manifest.version,
            rhsID: rhs.manifest.id,
            rhsDisplayName: rhs.localizedManifest(preferredLanguages: preferredLanguages).name,
            rhsVersion: rhs.manifest.version
        )
    }

    public static func areInIncreasingOrder(
        lhsID: String,
        lhsDisplayName: String,
        lhsVersion: String? = nil,
        rhsID: String,
        rhsDisplayName: String,
        rhsVersion: String? = nil
    ) -> Bool {
        switch (officialRanks[lhsID], officialRanks[rhsID]) {
        case let (left?, right?):
            if left != right { return left < right }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            let nameOrder = lhsDisplayName.localizedStandardCompare(rhsDisplayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            if lhsID != rhsID { return lhsID < rhsID }
        }
        if lhsID != rhsID { return lhsID < rhsID }
        if let lhsVersion, let rhsVersion, lhsVersion != rhsVersion {
            return lhsVersion.compare(rhsVersion, options: .numeric) == .orderedDescending
        }
        return false
    }

    public static func sorted(
        _ packages: [PluginPackage],
        preferredLanguages: [String] = [L10n.language]
    ) -> [PluginPackage] {
        packages.sorted {
            areInIncreasingOrder($0, $1, preferredLanguages: preferredLanguages)
        }
    }
}
