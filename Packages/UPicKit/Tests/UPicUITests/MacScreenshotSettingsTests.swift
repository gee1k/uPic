#if os(macOS)
import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import UPicUI

final class MacScreenshotSettingsTests: XCTestCase {
    func testNormalizedRectAndCoreGraphicsConversion() throws {
        // Dragging in any direction produces identical positive-size rect.
        let forward = MacScreenshotGeometry.normalizedRect(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 400, y: 600))
        let reverse = MacScreenshotGeometry.normalizedRect(from: CGPoint(x: 400, y: 600), to: CGPoint(x: 100, y: 200))
        let cross = MacScreenshotGeometry.normalizedRect(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 100, y: 600))
        XCTAssertEqual(forward, CGRect(x: 100, y: 200, width: 300, height: 400))
        XCTAssertEqual(reverse, forward)
        XCTAssertEqual(cross, forward)

        // Primary display (height 1080): AppKit maxY=600 -> CG y=1080-600=480.
        let primary = try XCTUnwrap(MacScreenshotGeometry.cgRect(fromAppKitRect: forward, primaryScreenHeight: 1080))
        XCTAssertEqual(primary, CGRect(x: 100, y: 480, width: 300, height: 400))

        // Secondary display positioned to the left and above primary.
        let secondaryAboveLeft = CGRect(x: -800, y: 1200, width: 500, height: 300)
        let cgAboveLeft = try XCTUnwrap(MacScreenshotGeometry.cgRect(fromAppKitRect: secondaryAboveLeft, primaryScreenHeight: 1080))
        XCTAssertEqual(cgAboveLeft, CGRect(x: -800, y: -420, width: 500, height: 300))

        // Secondary display positioned below primary.
        let secondaryBelow = CGRect(x: 200, y: -500, width: 250, height: 200)
        let cgBelow = try XCTUnwrap(MacScreenshotGeometry.cgRect(fromAppKitRect: secondaryBelow, primaryScreenHeight: 1080))
        XCTAssertEqual(cgBelow, CGRect(x: 200, y: 1380, width: 250, height: 200))

        // Tiny / degenerate / invalid inputs are rejected.
        XCTAssertNil(MacScreenshotGeometry.cgRect(fromAppKitRect: CGRect(x: 10, y: 10, width: 3.9, height: 50), primaryScreenHeight: 1080))
        XCTAssertNil(MacScreenshotGeometry.cgRect(fromAppKitRect: CGRect(x: 10, y: 10, width: 50, height: 2), primaryScreenHeight: 1080))
        XCTAssertNil(MacScreenshotGeometry.cgRect(fromAppKitRect: forward, primaryScreenHeight: 0))
        XCTAssertNil(MacScreenshotGeometry.cgRect(fromAppKitRect: forward, primaryScreenHeight: .nan))
        XCTAssertNil(MacScreenshotGeometry.cgRect(fromAppKitRect: CGRect(x: CGFloat.nan, y: 10, width: 100, height: 100), primaryScreenHeight: 1080))
    }

    func testOfficialPresetLaunchURLs() throws {
        XCTAssertNil(MacScreenshotTool.area.launchURL())
        XCTAssertNil(MacScreenshotTool.systemPicker.launchURL())

        XCTAssertEqual(
            MacScreenshotTool.cleanShotX.launchURL()?.absoluteString,
            "cleanshot://capture-area?action=copy"
        )
        XCTAssertEqual(
            MacScreenshotTool.shottr.launchURL()?.absoluteString,
            "shottr://grab/area?then=copy"
        )
        XCTAssertEqual(
            MacScreenshotTool.screenFloat.launchURL()?.absoluteString,
            "esssf2://sci-capture.at/?captureType=screenshot&shouldFloat=false"
        )

        let longshotURL = try XCTUnwrap(MacScreenshotTool.longshot.launchURL())
        let components = try XCTUnwrap(URLComponents(url: longshotURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "longshot")
        XCTAssertEqual(components.host, "x-callback-url")
        XCTAssertEqual(components.path, "/snip")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["func"], "start")
        XCTAssertEqual(query["channel"], "clipboard")
        XCTAssertEqual(query["type"], "data")
        XCTAssertEqual(query["x-source"], "uPic")
        XCTAssertEqual(query["x-success"], "upic://x-callback-url/acceptSnip?x-source=longshot")
        XCTAssertEqual(query["x-error"], "upic://x-callback-url/snipError?x-source=longshot")
        XCTAssertEqual(query["errorMessage"], "message")
    }

    func testOnlyToolsWithSuccessCallbacksSkipClipboardPolling() {
        XCTAssertTrue(MacScreenshotTool.longshot.usesSuccessCallback(customTemplate: ""))
        let template = "mytool://capture?ok={success}&err={error}"
        XCTAssertTrue(MacScreenshotTool.customURL.usesSuccessCallback(customTemplate: template))
        XCTAssertFalse(MacScreenshotTool.customURL.usesSuccessCallback(customTemplate: "mytool://capture?err={error}"))
        for tool in [MacScreenshotTool.cleanShotX, .shottr, .screenFloat] {
            XCTAssertFalse(tool.usesSuccessCallback(customTemplate: template))
        }
    }

    func testCustomURLTemplateExpansionAndSecurityRejection() throws {
        let shortcut = try XCTUnwrap(MacScreenshotTool.customURL.launchURL(
            customTemplate: "  shortcuts://run-shortcut?name=Snap  "
        ))
        XCTAssertEqual(shortcut.absoluteString, "shortcuts://run-shortcut?name=Snap")

        let callbackTemplate = "mytool://capture?ok={success}&err={error}"
        let expanded = try XCTUnwrap(MacScreenshotTool.customURL.launchURL(customTemplate: callbackTemplate))
        let components = try XCTUnwrap(URLComponents(url: expanded, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["ok"], "upic://x-callback-url/acceptSnip?x-source=custom")
        XCTAssertEqual(query["err"], "upic://x-callback-url/snipError?x-source=custom")

        for disallowed in [
            "",
            "   ",
            "not a valid url",
            "file:///etc/passwd",
            "FILE:///Applications/Calculator.app",
            "javascript:alert(1)",
            "data:text/plain;base64,SGVsbG8=",
            "about:blank",
            "blob:https://example.com/id",
            "upic://x-callback-url/acceptSnip",
            "UPIC://x-callback-url/acceptSnip",
        ] {
            XCTAssertNil(MacScreenshotTool.customURL.launchURL(customTemplate: disallowed), "Expected rejection for \(disallowed)")
        }
    }

    func testScreenshotCallbackParsing() throws {
        let accept = try XCTUnwrap(URL(string: "upic://x-callback-url/acceptSnip?x-source=longshot"))
        XCTAssertEqual(MacScreenshotCallback.parse(accept), .acceptSnip(source: "longshot"))

        let mixedCase = try XCTUnwrap(URL(string: "uPic://X-Callback-URL/acceptsnip/"))
        XCTAssertEqual(MacScreenshotCallback.parse(mixedCase), .acceptSnip(source: nil))

        let errorWithLongshotParam = try XCTUnwrap(URL(string: "upic://x-callback-url/snipError?x-source=longshot&errorMessage=Cancelled"))
        XCTAssertEqual(MacScreenshotCallback.parse(errorWithLongshotParam), .snipError(source: "longshot", message: "Cancelled"))

        let errorWithAlias = try XCTUnwrap(URL(string: "upic://x-callback-url/snipError?message=Failed"))
        XCTAssertEqual(MacScreenshotCallback.parse(errorWithAlias), .snipError(source: nil, message: "Failed"))

        for ignored in [
            "upic://finder-upload?receipt=123",
            "upic://share-notification?id=1",
            "upic://x-callback-url/unknownAction",
            "https://example.com/x-callback-url/acceptSnip",
        ] {
            let url = try XCTUnwrap(URL(string: ignored))
            XCTAssertNil(MacScreenshotCallback.parse(url), "Expected nil for \(ignored)")
        }
    }

    @MainActor func testPreferencesPersistenceAndDefaults() throws {
        let suite = "uPic-screenshot-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = MacScreenshotPreferences(defaults: defaults)
        XCTAssertEqual(prefs.tool, .area)
        XCTAssertEqual(prefs.customURLTemplate, "")
        XCTAssertTrue(prefs.isInstalled(.area))
        XCTAssertTrue(prefs.isInstalled(.systemPicker))

        prefs.tool = .longshot
        prefs.customURLTemplate = "shortcuts://run-shortcut?name=Snap"

        let reloaded = MacScreenshotPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.tool, .longshot)
        XCTAssertEqual(reloaded.customURLTemplate, "shortcuts://run-shortcut?name=Snap")
        XCTAssertEqual(reloaded.currentLaunchURL(), MacScreenshotTool.longshot.launchURL())

        // Unknown raw value falls back safely to .area.
        defaults.set("nonexistent-tool", forKey: "uPic.mac.screenshotTool")
        let fallback = MacScreenshotPreferences(defaults: defaults)
        XCTAssertEqual(fallback.tool, .area)
    }

    @MainActor func testMacImageSnapshotSurvivesPasteboardClear() async throws {
        let pngData = try Self.makeTinyPNG()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertTrue(board.setData(pngData, forType: .png))

        let snapshot = try XCTUnwrap(ClipboardImagePayload.captureMacSnapshot(from: board))
        // Simulate AppKit clearing the dragging pasteboard right after performDragOperation returns.
        board.clearContents()

        let maybeDecoded = try await ClipboardImagePayload.decode(snapshot)
        let decoded = try XCTUnwrap(maybeDecoded)
        XCTAssertEqual(decoded.data, pngData)
        XCTAssertEqual(decoded.fileExtension, "png")
        XCTAssertEqual(decoded.frameCount, 1)
    }

    private static func makeTinyPNG() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage() else {
            throw NSError(domain: "MacScreenshotSettingsTests", code: 1)
        }
        let mutable = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "MacScreenshotSettingsTests", code: 2)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "MacScreenshotSettingsTests", code: 3)
        }
        return mutable as Data
    }
}
#endif
