import AppKit
import SwiftUI
import StoreKitTest
import XCTest
@testable import UPicUI
import UPicDomain
@testable import uPic_macOS_ComponentReview

/// Captures shipping macOS purchase and main scenes inside an isolated native host.
/// Local StoreKit supplies metadata; this test never starts a transaction.
final class StoreCommerceHostedTests: XCTestCase {
    @MainActor func testNativePurchaseOffer() async throws {
        guard let directory = ProcessInfo.processInfo.environment["UPIC_STORE_CAPTURE_DIR"],
              ProcessInfo.processInfo.environment["UPIC_STORE_MAIN_SCENES"] != "1" else {
            throw XCTSkip("Store commerce capture runs only when UPIC_STORE_CAPTURE_DIR is set without UPIC_STORE_MAIN_SCENES.")
        }
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "commerce-macos", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState(); session.clearTransactions(); session.disableDialogs = true
        defer { session.clearTransactions() }
        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        let model = try await StoreScreenshotFixtures.makeModel()
        await model.entitlements.loadProducts()
        XCTAssertEqual(model.entitlements.proProduct?.price, Decimal(string: "7.99"))
        XCTAssertEqual(model.entitlements.trialProduct?.price, 0)
        XCTAssertTrue(session.allTransactions().isEmpty)
        struct ProSheetHost: View {
            @Bindable var model: AppModel
            var body: some View {
                Color.clear
                    .frame(width: 1080, height: 720)
                    .sheet(isPresented: $model.showPro) {
                        ProView(model: model)
                            .environment(\.controlActiveState, .key)
                    }
            }
        }
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: ProSheetHost(model: model).preferredColorScheme(.light))
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        model.showPro = true
        for _ in 0..<50 where window.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotNil(window.attachedSheet)
        try await Task.sleep(for: .milliseconds(500))
        NSApp.activate(ignoringOtherApps: true)
        window.attachedSheet?.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.entitlements.proProduct?.price, Decimal(string: "7.99"))
        XCTAssertEqual(model.entitlements.trialProduct?.price, 0)
        let output = URL(fileURLWithPath: directory).appendingPathComponent("offer.png")
        let previous = (try? FileManager.default.attributesOfItem(atPath: output.path)[.modificationDate] as? Date) ?? .distantPast
        StoreNativeCapture.index = 0
        StoreNativeCapture.export(from: window)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertGreaterThan(try XCTUnwrap(FileManager.default.attributesOfItem(atPath: output.path)[.modificationDate] as? Date), previous)
        let attachment = XCTAttachment(contentsOfFile: output)
        attachment.name = "native-purchase-offer"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(session.allTransactions().isEmpty)
    }

    @MainActor func testNativeMainScenes() async throws {
        guard let directory = ProcessInfo.processInfo.environment["UPIC_STORE_CAPTURE_DIR"],
              ProcessInfo.processInfo.environment["UPIC_STORE_MAIN_SCENES"] == "1" else {
            throw XCTSkip("Store main scene capture runs only when UPIC_STORE_MAIN_SCENES=1.")
        }
        NSApp.setActivationPolicy(.regular)
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        let model = try await StoreScreenshotFixtures.makeModel()
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 960, height: 630),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "uPic"
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: RootView(model: model).preferredColorScheme(.light))
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(900))

        let targetDir = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        func findView<T: NSView>(of type: T.Type, in view: NSView) -> T? {
            if let match = view as? T { return match }
            for subview in view.subviews {
                if let match = findView(of: type, in: subview) { return match }
            }
            return nil
        }

        func findAllViews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
            var matches: [T] = []
            if let match = view as? T { matches.append(match) }
            for subview in view.subviews {
                matches.append(contentsOf: findAllViews(of: type, in: subview))
            }
            return matches
        }

        func capture(_ targetWindow: NSWindow, name: String, contentOnly: Bool = false) throws {
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            targetWindow.makeKeyAndOrderFront(nil)
            let rootView = try XCTUnwrap(contentOnly ? targetWindow.contentView : (targetWindow.contentView?.superview ?? targetWindow.contentView))
            rootView.layoutSubtreeIfNeeded()
            let bounds = rootView.bounds
            let scale: CGFloat = 2
            let pixelWidth = max(1, Int((bounds.width * scale).rounded()))
            let pixelHeight = max(1, Int((bounds.height * scale).rounded()))
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = bounds.size
            rootView.cacheDisplay(in: bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: targetDir.appendingPathComponent(name + ".png"), options: .atomic)
        }

        let tabView = try XCTUnwrap(window.contentView.flatMap { findView(of: NSTabView.self, in: $0) })
        func selectTab(_ index: Int) {
            var responder: NSResponder? = tabView
            while let current = responder {
                if let controller = current as? NSTabViewController {
                    controller.selectedTabViewItemIndex = index
                    return
                }
                responder = current.nextResponder
            }
            tabView.selectTabViewItem(at: index)
        }

        // 01-upload
        selectTab(0)
        try await Task.sleep(for: .milliseconds(700))
        try capture(window, name: "01-upload")

        // 02-history
        selectTab(1)
        try await Task.sleep(for: .milliseconds(1_200))
        try capture(window, name: "02-history")

        // 03-preview (real HistoryPreviewView loading coast.png from 127.0.0.1:8349)
        let coastRecord = try XCTUnwrap(model.records.first { $0.id == UUID(uuidString: "00000000-0000-0000-0000-000000000101")! })
        let previewWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
                                     styleMask: [.titled, .closable],
                                     backing: .buffered, defer: false)
        previewWindow.isReleasedWhenClosed = false
        previewWindow.titleVisibility = .hidden
        previewWindow.titlebarAppearsTransparent = true
        previewWindow.appearance = NSAppearance(named: .aqua)
        previewWindow.contentView = NSHostingView(
            rootView: HistoryPreviewView(
                record: coastRecord,
                thumbnailData: historyThumbnailData(model: model, record: coastRecord),
                copy: { true }
            ).preferredColorScheme(.light)
        )
        window.beginSheet(previewWindow, completionHandler: nil)
        try await Task.sleep(for: .milliseconds(1_600))
        try capture(previewWindow, name: "03-preview", contentOnly: true)
        window.endSheet(previewWindow)
        previewWindow.orderOut(nil)
        try await Task.sleep(for: .milliseconds(400))

        // 04-targets
        selectTab(2)
        try await Task.sleep(for: .milliseconds(800))
        try capture(window, name: "04-targets")

        // 05-naming (scroll destination editor down to File Saving + Image Processing)
        if let contentView = window.contentView {
            let scrollViews = findAllViews(of: NSScrollView.self, in: contentView)
            if let editorScroll = scrollViews.max(by: { $0.bounds.width < $1.bounds.width }),
               let documentView = editorScroll.documentView {
                documentView.layoutSubtreeIfNeeded()
                let maxY = max(0, documentView.bounds.height - editorScroll.contentView.bounds.height)
                editorScroll.contentView.scroll(to: NSPoint(x: 0, y: documentView.isFlipped ? maxY : 0))
                editorScroll.reflectScrolledClipView(editorScroll.contentView)
            }
        }
        try await Task.sleep(for: .milliseconds(600))
        try capture(window, name: "05-naming")

        // 06-plugins
        selectTab(3)
        try await Task.sleep(for: .milliseconds(800))
        try capture(window, name: "06-plugins")
    }
}
