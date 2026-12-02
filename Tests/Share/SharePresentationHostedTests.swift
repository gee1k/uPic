import Foundation
import SwiftUI
import UniformTypeIdentifiers
import XCTest
import UPicDomain
@testable import UPicUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Native rendering smoke test only. Strict AX/full-text geometry assertions
/// live in Tests/PresentationHost/UITests and run through XCUITest. These PNGs
/// are component evidence, not extension-launch or system sharing-flow evidence.
final class SharePresentationHostedTests: XCTestCase {
    #if os(macOS)
    /// Render the production panel in the same plain NSHostingView used by
    /// the extension, deliberately without an NSWindow toolbar. These images
    /// cover compact and narrower viewports with overflowing form content;
    /// real action visibility and clicks require an external UI-test bridge.
    @MainActor func testMacSharePanelRendersCompactNativePNGsWithoutWindowToolbar() async throws {
        for size in [NSSize(width: 460, height: 420), NSSize(width: 360, height: 300)] {
            let panel = MacSharePanel(closeTitle: "取消", canClose: true,
                                     showsUpload: true, canUpload: true, isClosing: false,
                                     close: { XCTFail("Rendering must never close the share.") },
                                     upload: { XCTFail("Rendering must never submit files.") }) {
                Form {
                    Section {
                        ForEach(0..<30, id: \.self) { index in
                            Text("Shared file \(index): enough rows to exceed the compact share viewport.")
                        }
                    }
                }.formStyle(.grouped)
            }
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: panel)
            host.sizingOptions = []
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.size, size)
            XCTAssertNil(window.toolbar, "The panel must be hosted without a native toolbar.")
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                let attachment = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
                attachment.name = "Share panel fixed actions - \(Int(size.width)) x \(Int(size.height))"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    #endif

    @MainActor func testLargeTextResultComponentsRenderNativePNGs() async throws {
        continueAfterFailure = true
        let target = Destination(name: "本机分享排版测试", pluginID: "test.share.presentation")
        let prefix = "旅行照片_同一相册_需要完整名称确认上传结果_"
        let jobs = [
            UploadJob(destination: target, pluginVersion: "1.0.0",
                      filename: prefix + "海边日出第一张_原始文件.heic", stagedFileName: "unused-success.heic",
                      objectKey: "unused-success.heic", state: .succeeded,
                      resultURL: "https://example.invalid/synthetic-success.heic"),
            UploadJob(destination: target, pluginVersion: "1.0.0",
                      filename: prefix + "山间日出第二张_原始文件.heic", stagedFileName: "unused-failure.heic",
                      objectKey: "unused-failure.heic", state: .failed,
                      errorMessage: "测试失败：访问权限不足，请检查上传目标。")
        ]
        for job in jobs {
            try await renderAndCheck(job)
        }
    }

    @MainActor private func content(_ job: UploadJob) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ShareJobStatusView(job: job) {
                XCTFail("Layout acceptance must never invoke copying.")
                return false
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .environment(\.dynamicTypeSize, .accessibility5)
        #if os(macOS)
        // macOS does not adopt iOS's preferred content-size category. Exercise
        // its actual native text layout at a comparably enlarged body size.
        .font(.system(size: 34))
        .background(Color(nsColor: .windowBackgroundColor))
        #else
        .font(.body)
        .background(Color(uiColor: .systemBackground))
        #endif
    }

    #if os(iOS)
    @MainActor private func renderAndCheck(_ job: UploadJob) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: content(job))
        host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        await Task.yield()
        host.view.layoutIfNeeded()
        XCTAssertGreaterThan(host.view.bounds.width, 0)
        XCTAssertGreaterThan(host.view.bounds.height, 0)
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
        XCTAssertEqual(image.size, host.view.bounds.size)
        attach(image.pngData(), state: job.state)
    }

    #elseif os(macOS)
    @MainActor private func renderAndCheck(_ job: UploadJob) async throws {
        let previous = NSApp.keyWindow
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 700),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Synthetic share result component"
        let host = NSHostingView(rootView: content(job))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close(); previous?.makeKey() }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.bounds.width, 0)
        XCTAssertGreaterThan(host.bounds.height, 0)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)
        XCTAssertGreaterThan(bitmap.pixelsHigh, 0)
        attach(bitmap.representation(using: .png, properties: [:]), state: job.state)
    }

    #endif

    @MainActor private func attach(_ png: Data?, state: UploadState) {
        if let png {
            XCTAssertFalse(png.isEmpty)
            let image = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
            image.name = "Share result component - \(state.rawValue) - large text"
            image.lifetime = .keepAlways
            add(image)
        } else { XCTFail("Native component rendering must produce a PNG attachment.") }
    }
}
