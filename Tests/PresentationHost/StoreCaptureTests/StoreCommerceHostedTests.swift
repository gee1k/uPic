import AppKit
import SwiftUI
import StoreKitTest
import XCTest
import UPicUI
@testable import uPic_macOS_ComponentReview

/// Captures the shipping purchase sheet inside an isolated native host. Local
/// StoreKit supplies metadata; this test never starts a transaction.
final class StoreCommerceHostedTests: XCTestCase {
    @MainActor func testNativePurchaseOffer() async throws {
        guard let directory = ProcessInfo.processInfo.environment["UPIC_STORE_CAPTURE_DIR"] else {
            throw XCTSkip("Store capture runs only when UPIC_STORE_CAPTURE_DIR is set.")
        }
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "commerce-macos", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState(); session.clearTransactions(); session.disableDialogs = true
        defer { session.clearTransactions() }
        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        let model = try await StoreScreenshotFixtures.makeModel()
        await model.entitlements.loadProducts()
        XCTAssertEqual(model.entitlements.proProduct?.price, Decimal(string: "3.99"))
        XCTAssertEqual(model.entitlements.trialProduct?.price, 0)
        XCTAssertTrue(session.allTransactions().isEmpty)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: RootView(model: model).preferredColorScheme(.light))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        model.showPro = true
        for _ in 0..<50 where window.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotNil(window.attachedSheet)
        try await Task.sleep(for: .milliseconds(500))
        window.attachedSheet?.makeKey()
        XCTAssertEqual(model.entitlements.proProduct?.price, Decimal(string: "3.99"))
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
}
