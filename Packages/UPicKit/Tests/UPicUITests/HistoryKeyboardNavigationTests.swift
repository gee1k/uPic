import CoreGraphics
import Foundation
import Testing
@testable import UPicUI

@Suite struct HistoryKeyboardNavigationTests {
    @Test func emptyRecordsAlwaysReturnNil() {
        for action in [HistoryNavigationAction.left, .right, .up, .down, .first, .last] {
            #expect(HistoryKeyboardNavigation.nextSelection(in: [], current: nil, action: action, columns: 4) == nil)
            #expect(HistoryKeyboardNavigation.nextSelection(in: [], current: UUID(), action: action, columns: 1) == nil)
        }
    }

    @Test func initialSelectionStartsAtExpectedEdgeWhenCurrentIsNilOrStale() {
        let ids = (0..<5).map { _ in UUID() }
        let stale = UUID()
        for current in [nil, stale] {
            #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: current, action: .right, columns: 4) == ids[0])
            #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: current, action: .down, columns: 4) == ids[0])
            #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: current, action: .first, columns: 4) == ids[0])
            #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: current, action: .left, columns: 4) == ids[4])
            #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: current, action: .up, columns: 4) == ids[4])
            #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: current, action: .last, columns: 4) == ids[4])
        }
    }

    @Test func singleColumnTableMovesByOneAndClampsAtBounds() {
        let ids = (0..<4).map { _ in UUID() }
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[0], action: .up, columns: 1) == ids[0])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[0], action: .down, columns: 1) == ids[1])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[2], action: .up, columns: 1) == ids[1])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[3], action: .down, columns: 1) == ids[3])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[2], action: .first, columns: 1) == ids[0])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[1], action: .last, columns: 1) == ids[3])
    }

    @Test func multiColumnGridNavigatesRowsColumnsAndPartialLastRow() {
        // 4 columns, 6 items:
        // Row 0: [0, 1, 2, 3]
        // Row 1: [4, 5]
        let ids = (0..<6).map { _ in UUID() }

        // Horizontal wraps continuously across rows and clamps at first/last.
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[0], action: .left, columns: 4) == ids[0])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[3], action: .right, columns: 4) == ids[4])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[4], action: .left, columns: 4) == ids[3])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[5], action: .right, columns: 4) == ids[5])

        // Vertical moves by column stride, clamps to last item when stepping onto partial last row,
        // and stays put when already on the first or last row.
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[0], action: .down, columns: 4) == ids[4])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[1], action: .down, columns: 4) == ids[5])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[2], action: .down, columns: 4) == ids[5])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[3], action: .down, columns: 4) == ids[5])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[4], action: .down, columns: 4) == ids[4])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[5], action: .down, columns: 4) == ids[5])

        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[4], action: .up, columns: 4) == ids[0])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[5], action: .up, columns: 4) == ids[1])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[2], action: .up, columns: 4) == ids[2])
    }

    @Test func rightToLeftMirrorsHorizontalNavigation() {
        let ids = (0..<4).map { _ in UUID() }
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[1], action: .left, columns: 4, isRightToLeft: true) == ids[2])
        #expect(HistoryKeyboardNavigation.nextSelection(in: ids, current: ids[1], action: .right, columns: 4, isRightToLeft: true) == ids[0])
    }

    @Test func removalSelectsNextSurvivingRecordOrFallsBackToThePreviousOne() {
        let ids = (0..<5).map { _ in UUID() }
        let remaining: Set<UUID> = [ids[0], ids[3], UUID()]
        #expect(HistoryKeyboardNavigation.selectionAfterRemoval(of: ids[1], from: ids, remaining: remaining) == ids[3])
        #expect(HistoryKeyboardNavigation.selectionAfterRemoval(of: ids[4], from: ids, remaining: remaining) == ids[3])
        #expect(HistoryKeyboardNavigation.selectionAfterRemoval(of: ids[0], from: ids, remaining: []) == nil)
        #expect(HistoryKeyboardNavigation.selectionAfterRemoval(of: UUID(), from: ids, remaining: remaining) == nil)
    }

    @Test func gridColumnCountMatchesAdaptiveWidths() {
        #expect(HistoryKeyboardNavigation.gridColumnCount(availableWidth: 0) == 1)
        #expect(HistoryKeyboardNavigation.gridColumnCount(availableWidth: 184) == 1)
        #expect(HistoryKeyboardNavigation.gridColumnCount(availableWidth: 382) == 2)
        #expect(HistoryKeyboardNavigation.gridColumnCount(availableWidth: 596) == 3)
        #expect(HistoryKeyboardNavigation.gridColumnCount(availableWidth: 856) == 4)
        #expect(HistoryKeyboardNavigation.gridColumnCount(availableWidth: 1060) == 5)
    }
}
