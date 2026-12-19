import CoreGraphics
import Foundation

enum HistoryNavigationAction: Equatable, Sendable {
    case left
    case right
    case up
    case down
    case first
    case last
}

/// Pure keyboard-selection and grid-column calculations shared by macOS History grid and table views.
enum HistoryKeyboardNavigation {
    static let gridMinimumItemWidth: CGFloat = 184
    static let gridSpacing: CGFloat = 14

    static func gridColumnCount(
        availableWidth: CGFloat,
        minimumItemWidth: CGFloat = gridMinimumItemWidth,
        spacing: CGFloat = gridSpacing
    ) -> Int {
        guard availableWidth > minimumItemWidth, minimumItemWidth > 0 else { return 1 }
        return max(1, Int(floor((availableWidth + spacing) / (minimumItemWidth + spacing))))
    }

    /// Prefer the next surviving row in the old visual order, then the preceding row.
    static func selectionAfterRemoval(of id: UUID, from oldIDs: [UUID], remaining: Set<UUID>) -> UUID? {
        guard let index = oldIDs.firstIndex(of: id) else { return nil }
        return oldIDs.dropFirst(index + 1).first(where: remaining.contains)
            ?? oldIDs.prefix(index).last(where: remaining.contains)
    }

    static func nextSelection(
        in recordIDs: [UUID],
        current: UUID?,
        action: HistoryNavigationAction,
        columns: Int,
        isRightToLeft: Bool = false
    ) -> UUID? {
        guard !recordIDs.isEmpty else { return nil }
        let stride = max(1, columns)
        let normalizedAction: HistoryNavigationAction
        if isRightToLeft {
            switch action {
            case .left: normalizedAction = .right
            case .right: normalizedAction = .left
            default: normalizedAction = action
            }
        } else {
            normalizedAction = action
        }

        switch normalizedAction {
        case .first:
            return recordIDs.first
        case .last:
            return recordIDs.last
        default:
            break
        }

        guard let current, let index = recordIDs.firstIndex(of: current) else {
            switch normalizedAction {
            case .right, .down, .first:
                return recordIDs.first
            case .left, .up, .last:
                return recordIDs.last
            }
        }

        let targetIndex: Int
        switch normalizedAction {
        case .left:
            targetIndex = max(0, index - 1)
        case .right:
            targetIndex = min(recordIDs.count - 1, index + 1)
        case .up:
            let row = index / stride
            targetIndex = row > 0 ? index - stride : index
        case .down:
            let row = index / stride
            let lastRow = (recordIDs.count - 1) / stride
            targetIndex = row < lastRow ? min(recordIDs.count - 1, index + stride) : index
        case .first:
            targetIndex = 0
        case .last:
            targetIndex = recordIDs.count - 1
        }
        return recordIDs[targetIndex]
    }
}
