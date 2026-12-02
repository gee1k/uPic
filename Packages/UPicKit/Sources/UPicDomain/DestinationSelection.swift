import UPicLocalization
import Foundation

/// Resolve a shortcut's target without silently choosing among equal names.
public enum DestinationSelection {
    public enum Failure: LocalizedError, Equatable, Sendable {
        case ambiguousName, identifiedDestinationNotFound, namedDestinationNotFound, defaultDestinationNotFound

        public var errorDescription: String? {
            switch self {
            case .ambiguousName: L10n.tr("存在多个同名上传目标，请在快捷指令中选择具体的上传目标。")
            case .identifiedDestinationNotFound: L10n.tr("所选上传目标已删除或不在当前账户中，请重新选择。")
            case .namedDestinationNotFound: L10n.tr("找不到这个上传目标，请检查快捷指令中的目标名称。")
            case .defaultDestinationNotFound: L10n.tr("请在 uPic 中设置默认上传目标，或在快捷指令中选择上传目标。")
            }
        }
    }

    public static func resolve(targetID: UUID? = nil, name: String?, defaultID: UUID?, destinations: [Destination]) throws -> Destination {
        let available = destinations.filter { $0.deletedAt == nil }
        if let targetID {
            guard let destination = available.first(where: { $0.id == targetID }) else {
                throw Failure.identifiedDestinationNotFound
            }
            return destination
        }
        if let name {
            let matches = available.filter { $0.name == name }
            guard matches.count <= 1 else { throw Failure.ambiguousName }
            guard let destination = matches.first else { throw Failure.namedDestinationNotFound }
            return destination
        }
        guard let defaultID, let destination = available.first(where: { $0.id == defaultID }) else {
            throw Failure.defaultDestinationNotFound
        }
        return destination
    }

    /// Names are presentation only: keep equal names as separate UUID choices.
    public static func suggested(defaultID: UUID?, destinations: [Destination]) -> [Destination] {
        destinations.filter { $0.deletedAt == nil }.sorted { lhs, rhs in
            if (lhs.id == defaultID) != (rhs.id == defaultID) { return lhs.id == defaultID }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }
}
