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

    @MainActor func testMacSharePanelWithCopyAsRendersCompactAndMultiFileNativePNGs() async throws {
        let target = Destination(name: "Cloudflare R2", pluginID: "app.upic.s3",
                                 configuration: ["_upic.storageService": "r2"])
        let presets = [
            OutputTemplatePreset(name: "BBCode", template: "[img]{url}[/img]"),
            OutputTemplatePreset(name: "Figure", template: "<figure>{url}</figure>")
        ]
        let singleJob = UploadJob(destination: target, pluginVersion: "1.0.0",
                                  filename: "IMG_1278.PNG", stagedFileName: "unused.png",
                                  objectKey: "IMG_1278.PNG", state: .succeeded,
                                  resultURL: "https://example.invalid/IMG_1278.PNG",
                                  originalByteCount: 4_200_000, uploadedByteCount: 1_100_000)
        let secondJob = UploadJob(position: 1, destination: target, pluginVersion: "1.0.0",
                                  filename: "IMG_1279.PNG", stagedFileName: "unused2.png",
                                  objectKey: "IMG_1279.PNG", state: .succeeded,
                                  resultURL: "https://example.invalid/IMG_1279.PNG")
        let cases: [(name: String, jobs: [UploadJob], size: NSSize, locale: String)] = [
            ("mac-share-single-compressed-460-zh", [singleJob], NSSize(width: 460, height: 340), "zh_CN"),
            ("mac-share-single-compressed-360-en", [singleJob], NSSize(width: 360, height: 340), "en_US"),
            ("mac-share-multi-compressed-460-zh", [singleJob, secondJob], NSSize(width: 460, height: 420), "zh_CN"),
            ("mac-share-multi-compressed-360-en", [singleJob, secondJob], NSSize(width: 360, height: 420), "en_US")
        ]
        for testCase in cases {
            let output = testCase.jobs.compactMap(\.resultURL).joined(separator: "\n")
            let panel = MacSharePanel(
                closeTitle: testCase.locale == "en_US" ? "Done" : "完成",
                canClose: true,
                showsUpload: false,
                canUpload: false,
                isClosing: false,
                close: { XCTFail("Rendering must never close the share.") },
                upload: { XCTFail("Rendering must never submit files.") },
                resultOutput: output,
                successfulCount: testCase.jobs.count,
                resultIsFinal: true,
                copy: { XCTFail("Rendering must never invoke copy."); return false },
                customTemplates: presets,
                copyAs: { _, _ in XCTFail("Rendering must never invoke copyAs."); return false }
            ) {
                ScrollView {
                    MacShareResults(
                        jobs: testCase.jobs,
                        destination: target,
                        customTemplates: presets,
                        copy: { _ in XCTFail("Rendering must never invoke copy."); return false },
                        copyAs: { _, _, _ in XCTFail("Rendering must never invoke copyAs."); return false }
                    )
                    .padding(20)
                }
            }
            .environment(\.locale, Locale(identifier: testCase.locale))
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: testCase.size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: panel)
            host.sizingOptions = []
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.size, testCase.size)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertFalse(png.isEmpty)
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
            attachment.name = testCase.name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    #endif

    #if os(iOS)
    /// Verifies that adding the Copy As Menu inside the iOS grouped Form does NOT
    /// trigger SwiftUI's ~250pt blank vertical Form+Menu expansion and renders cleanly
    /// at iPhone width in dark/light mode and zh-Hans/en for single and multi-file shares.
    @MainActor func testIOSShareResultsWithCopyAsHasNoBlankVerticalExpansion() async throws {
        let target = Destination(name: "Cloudflare R2", pluginID: "app.upic.s3",
                                 configuration: ["_upic.storageService": "r2"])
        let presets = [
            OutputTemplatePreset(name: "BBCode", template: "[img]{url}[/img]"),
            OutputTemplatePreset(name: "Figure", template: "<figure>{url}</figure>")
        ]
        let single = UploadJob(destination: target, pluginVersion: "1.0.0",
                               filename: "IMG_1278.PNG", stagedFileName: "unused.png",
                               objectKey: "IMG_1278.PNG", state: .succeeded,
                               resultURL: "https://example.invalid/IMG_1278.PNG",
                               originalByteCount: 4_200_000, uploadedByteCount: 1_100_000)
        let second = UploadJob(position: 1, destination: target, pluginVersion: "1.0.0",
                               filename: "IMG_1279.PNG", stagedFileName: "unused2.png",
                               objectKey: "IMG_1279.PNG", state: .succeeded,
                               resultURL: "https://example.invalid/IMG_1279.PNG")
        let failed = UploadJob(position: 2, destination: target, pluginVersion: "1.0.0",
                               filename: "IMG_1280.PNG", stagedFileName: "unused3.png",
                               objectKey: "IMG_1280.PNG", state: .failed,
                               errorMessage: "Upload failed")

        let scenarios: [(name: String, jobs: [UploadJob], dark: Bool, locale: String, largeText: Bool)] = [
            ("ios-share-single-compressed-dark-zh", [single], true, "zh_CN", false),
            ("ios-share-single-compressed-light-en", [single], false, "en_US", false),
            ("ios-share-single-compressed-ax3-dark-zh", [single], true, "zh_CN", true),
            ("ios-share-multi-compressed-dark-zh", [single, second, failed], true, "zh_CN", false),
            ("ios-share-multi-compressed-light-en", [single, second], false, "en_US", false),
            ("ios-share-multi-compressed-ax3-dark-zh", [single, second], true, "zh_CN", true)
        ]

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }

        for scenario in scenarios {
            let output = scenario.jobs.compactMap { $0.state == .succeeded ? $0.resultURL : nil }.joined(separator: "\n")
            let view = NavigationStack {
                Form {
                    IOSShareResults(
                        jobs: scenario.jobs,
                        destination: target,
                        successfulOutput: output,
                        customTemplates: presets,
                        copyAll: { XCTFail("Rendering must never invoke copyAll."); return false },
                        copyAllAs: { _, _ in XCTFail("Rendering must never invoke copyAllAs."); return false },
                        copy: { _ in XCTFail("Rendering must never invoke copy."); return false },
                        copyAs: { _, _, _ in XCTFail("Rendering must never invoke copyAs."); return false }
                    )
                }
                .formStyle(.grouped)
                .navigationTitle(scenario.locale == "en_US" ? "Upload with uPic" : "通过 uPic 上传")
                .navigationBarTitleDisplayMode(.inline)
            }
            .environment(\.locale, Locale(identifier: scenario.locale))
            .environment(\.dynamicTypeSize, scenario.largeText ? .accessibility3 : .large)
            .preferredColorScheme(scenario.dark ? .dark : .light)

            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            let host = UIHostingController(rootView: view)
            host.overrideUserInterfaceStyle = scenario.dark ? .dark : .light
            if scenario.largeText {
                host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            }
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

            for _ in 0..<4 {
                await Task.yield()
                try await Task.sleep(for: .milliseconds(50))
            }
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()

            // Verify the grouped Form collection view has zero ~250pt Menu expansion cells.
            if let collectionView = findCollectionView(in: host.view) {
                collectionView.layoutIfNeeded()
                let sections = collectionView.numberOfSections
                XCTAssertEqual(sections, 3, "\(scenario.name): expected summary, status, and actions sections")
                let actionsSection = sections - 1
                let actionRowCount = collectionView.numberOfItems(inSection: actionsSection)
                XCTAssertEqual(actionRowCount, 3, "\(scenario.name): expected Copy, Copy As, and Share rows")
                let maxActionRowHeight: CGFloat = scenario.largeText ? 150 : 90
                for row in 0..<actionRowCount {
                    let indexPath = IndexPath(item: row, section: actionsSection)
                    let cell = collectionView.cellForItem(at: indexPath)
                    let height = cell?.frame.height ?? collectionView.layoutAttributesForItem(at: indexPath)?.frame.height ?? 0
                    XCTAssertGreaterThanOrEqual(height, 40, "\(scenario.name) row \(row) too small: \(height)")
                    XCTAssertLessThan(height, maxActionRowHeight, "\(scenario.name) row \(row) expanded vertically (Form+Menu bug): \(height)pt")
                }
                // Check multi-file job cells don't suffer ~250pt expansion either.
                if scenario.jobs.count > 1 && !scenario.largeText {
                    let statusSection = 1
                    for row in 0..<collectionView.numberOfItems(inSection: statusSection) {
                        let indexPath = IndexPath(item: row, section: statusSection)
                        let height = collectionView.cellForItem(at: indexPath)?.frame.height
                            ?? collectionView.layoutAttributesForItem(at: indexPath)?.frame.height ?? 0
                        XCTAssertLessThan(height, 180, "\(scenario.name) job row \(row) expanded unexpectedly: \(height)pt")
                    }
                }
            }

            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let png = try XCTUnwrap(image.pngData())
            XCTAssertFalse(png.isEmpty)
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
            attachment.name = scenario.name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func findCollectionView(in view: UIView) -> UICollectionView? {
        if let cv = view as? UICollectionView { return cv }
        for subview in view.subviews {
            if let found = findCollectionView(in: subview) { return found }
        }
        return nil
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
                      resultURL: "https://example.invalid/synthetic-success.heic",
                      originalByteCount: 4_200_000, uploadedByteCount: 1_100_000),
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
