#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import UPicUI

final class MacWorkspaceTabBarTests: XCTestCase {
    @MainActor func testTabBarSizeAndToolbarPositionStayInvariantAcrossAllPages() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        for localeID in ["zh-Hans", "en"] {
            for badgeCount in [0, 2] {
                let state = WorkspaceTabBarState()
                state.pluginsBadgeCount = badgeCount
                let host = NSHostingView(
                    rootView: MacWorkspaceTabBar(state: state) { state.selected = $0 }
                        .environment(\.locale, Locale(identifier: localeID))
                )
                host.sizingOptions = [.intrinsicContentSize]
                host.frame = NSRect(origin: .zero, size: host.fittingSize)

                let window = NSWindow(
                    contentRect: NSRect(x: -3000, y: -3000, width: 880, height: 580),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                let toolbar = NSToolbar(identifier: "com.svend.uPic.tabBarTest.\(localeID).\(badgeCount)")
                let delegate = ToolbarHostDelegate(host: host)
                toolbar.delegate = delegate
                toolbar.displayMode = .iconOnly
                toolbar.centeredItemIdentifiers = [ToolbarHostDelegate.itemID]
                window.toolbar = toolbar
                window.toolbarStyle = .unified
                window.titlebarSeparatorStyle = .line
                window.orderFront(nil)
                defer { window.orderOut(nil) }

                try await Task.sleep(for: .milliseconds(150))
                let baselineIntrinsic = host.intrinsicContentSize
                let baselineFrameInWindow = host.convert(host.bounds, to: nil)
                XCTAssertGreaterThan(baselineIntrinsic.width, 0)

                for page in WorkspacePage.allCases {
                    state.selected = page
                    try await Task.sleep(for: .milliseconds(120))
                    XCTAssertEqual(
                        host.intrinsicContentSize.width,
                        baselineIntrinsic.width,
                        accuracy: 0.001,
                        "Tab bar width shifted when selecting \(page.rawValue) in \(localeID) (badge=\(badgeCount))"
                    )
                    XCTAssertEqual(
                        host.intrinsicContentSize.height,
                        baselineIntrinsic.height,
                        accuracy: 0.001,
                        "Tab bar height shifted when selecting \(page.rawValue) in \(localeID) (badge=\(badgeCount))"
                    )
                    let frameInWindow = host.convert(host.bounds, to: nil)
                    XCTAssertEqual(
                        frameInWindow.origin.x,
                        baselineFrameInWindow.origin.x,
                        accuracy: 0.001,
                        "Centered toolbar X shifted when selecting \(page.rawValue) in \(localeID) (badge=\(badgeCount))"
                    )
                    XCTAssertEqual(
                        frameInWindow.width,
                        baselineFrameInWindow.width,
                        accuracy: 0.001,
                        "Centered toolbar width shifted when selecting \(page.rawValue) in \(localeID) (badge=\(badgeCount))"
                    )
                }
            }
        }
    }
}

private final class ToolbarHostDelegate: NSObject, NSToolbarDelegate {
    static let itemID = NSToolbarItem.Identifier("com.svend.uPic.tabBarTest.item")
    let host: NSView
    init(host: NSView) { self.host = host }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.itemID] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.itemID] }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.view = host
        return item
    }
}
#endif
