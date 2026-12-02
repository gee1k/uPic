#if os(macOS)
import UPicLocalization
import AppKit
import Foundation
import Observation
import SwiftUI

/// Supported macOS screenshot capture providers.
/// Built-in modes rely exclusively on App Sandbox-safe ScreenCaptureKit APIs.
/// Third-party presets use only officially documented URL Schemes.
public enum MacScreenshotTool: String, CaseIterable, Identifiable, Sendable {
    case area
    case systemPicker
    case cleanShotX
    case shottr
    case longshot
    case screenFloat
    case customURL

    public var id: String { rawValue }

    public var isExternal: Bool {
        switch self {
        case .area, .systemPicker: false
        case .cleanShotX, .shottr, .longshot, .screenFloat, .customURL: true
        }
    }

    public var title: String {
        switch self {
        case .area: L10n.tr("内置 · 自由框选")
        case .systemPicker: L10n.tr("内置 · 窗口或屏幕")
        case .cleanShotX: "CleanShot X"
        case .shottr: "Shottr"
        case .longshot: "Longshot"
        case .screenFloat: "ScreenFloat 2"
        case .customURL: L10n.tr("自定义 URL / 快捷指令")
        }
    }

    public var menuItemTitle: String {
        switch self {
        case .area, .systemPicker:
            L10n.tr("截图并上传…")
        case .cleanShotX:
            L10n.tr("截图并上传（CleanShot X）…")
        case .shottr:
            L10n.tr("截图并上传（Shottr）…")
        case .longshot:
            L10n.tr("截图并上传（Longshot）…")
        case .screenFloat:
            L10n.tr("截图并上传（ScreenFloat 2）…")
        case .customURL:
            L10n.tr("截图并上传（自定义）…")
        }
    }

    public var setupHint: String {
        switch self {
        case .area:
            L10n.tr("拖动画布自由框选任意区域，松开后自动上传；首次使用需在系统设置中授予屏幕录制权限。")
        case .systemPicker:
            L10n.tr("使用 macOS 原生窗口或屏幕选择器截取整窗或整屏，无需提前授予常驻屏幕录制权限。")
        case .cleanShotX:
            L10n.tr("通过 CleanShot X 官方 URL Scheme 启动区域截图并自动复制，uPic 检测到剪贴板新截图后自动上传。")
        case .shottr:
            L10n.tr("需先在 Shottr 的 Settings → Advanced 中开启 URL Scheme API；截图复制后 uPic 自动上传。")
        case .longshot:
            L10n.tr("通过 Longshot 官方 x-callback-url 启动截图与标注，完成后自动回调 uPic 读取剪贴板并上传。")
        case .screenFloat:
            L10n.tr("通过 ScreenFloat 2 官方 URL Scheme 启动截图；请在 ScreenFloat 中开启自动复制到剪贴板，uPic 将自动检测上传。")
        case .customURL:
            L10n.tr("填写任意截图工具或系统快捷指令的 URL Scheme；支持 {success} 与 {error} 回调占位符，也自动监听截图后的剪贴板图片。")
        }
    }

    /// URL scheme probe used to detect whether a preset external app is installed.
    public var installationProbeURL: URL? {
        switch self {
        case .area, .systemPicker, .customURL: nil
        case .cleanShotX: URL(string: "cleanshot://")
        case .shottr: URL(string: "shottr://")
        case .longshot: URL(string: "longshot://")
        case .screenFloat: URL(string: "esssf2://")
        }
    }

    /// Builds the launch URL for an external screenshot tool. Returns `nil` for built-in modes
    /// or when a custom template is empty, malformed, or uses a disallowed scheme.
    public func launchURL(customTemplate: String = "") -> URL? {
        switch self {
        case .area, .systemPicker:
            return nil
        case .cleanShotX:
            return URL(string: "cleanshot://capture-area?action=copy")
        case .shottr:
            return URL(string: "shottr://grab/area?then=copy")
        case .longshot:
            var components = URLComponents()
            components.scheme = "longshot"
            components.host = "x-callback-url"
            components.path = "/snip"
            components.queryItems = [
                URLQueryItem(name: "func", value: "start"),
                URLQueryItem(name: "channel", value: "clipboard"),
                URLQueryItem(name: "type", value: "data"),
                URLQueryItem(name: "x-source", value: "uPic"),
                URLQueryItem(name: "x-success", value: MacScreenshotCallback.successURLString(source: "longshot")),
                URLQueryItem(name: "x-error", value: MacScreenshotCallback.errorURLString(source: "longshot")),
                URLQueryItem(name: "errorMessage", value: "message"),
            ]
            return components.url
        case .screenFloat:
            return URL(string: "esssf2://sci-capture.at/?captureType=screenshot&shouldFloat=false")
        case .customURL:
            return Self.resolveCustomURL(template: customTemplate)
        }
    }

    static func resolveCustomURL(template: String) -> URL? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let encodedSuccess = MacScreenshotCallback.successURLString(source: "custom")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let encodedError = MacScreenshotCallback.errorURLString(source: "custom")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let expanded = trimmed
            .replacingOccurrences(of: "{success}", with: encodedSuccess)
            .replacingOccurrences(of: "{error}", with: encodedError)
        guard let url = URL(string: expanded), let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            return nil
        }
        // Reject file/script/self schemes so custom templates only invoke external apps.
        let disallowed: Set<String> = ["file", "javascript", "data", "about", "blob", "upic"]
        guard !disallowed.contains(scheme) else { return nil }
        return url
    }
}

/// Parses and constructs `upic://x-callback-url/...` clipboard-handoff callbacks
/// from external screenshot apps (such as Longshot or Apple Shortcuts).
/// Only clipboard image reads are triggered—never arbitrary filesystem paths.
public enum MacScreenshotCallback: Equatable, Sendable {
    case acceptSnip(source: String?)
    case snipError(source: String?, message: String?)

    public static func successURLString(source: String) -> String {
        "upic://x-callback-url/acceptSnip?x-source=\(source)"
    }

    public static func errorURLString(source: String) -> String {
        "upic://x-callback-url/snipError?x-source=\(source)"
    }

    public static func parse(_ url: URL) -> Self? {
        guard url.scheme?.lowercased() == "upic" else { return nil }
        let host = url.host?.lowercased() ?? ""
        guard host == "x-callback-url" else { return nil }
        let action = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let source = items.first { $0.name.lowercased() == "x-source" }?.value
        switch action {
        case "acceptsnip":
            return .acceptSnip(source: source)
        case "sniperror":
            let message = items.first {
                let lower = $0.name.lowercased()
                return lower == "errormessage" || lower == "message" || lower == "error"
            }?.value
            return .snipError(source: source, message: message)
        default:
            return nil
        }
    }
}

/// Pure coordinate transforms for macOS multi-display area screenshots.
public enum MacScreenshotGeometry {
    public static let minimumSelectionPoints: CGFloat = 4

    /// Normalizes two drag endpoints into a positive-size rectangle.
    public static func normalizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        let minX = min(start.x, end.x)
        let minY = min(start.y, end.y)
        return CGRect(x: minX, y: minY, width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    /// Converts a global AppKit rectangle (origin at primary screen's bottom-left,
    /// Y increasing upward) to CoreGraphics / ScreenCaptureKit display-space
    /// coordinates (origin at primary screen's top-left, Y increasing downward).
    public static func cgRect(fromAppKitRect rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect? {
        guard primaryScreenHeight.isFinite, primaryScreenHeight > 0 else { return nil }
        let standardized = rect.standardized
        guard standardized.origin.x.isFinite, standardized.origin.y.isFinite,
              standardized.width.isFinite, standardized.height.isFinite,
              standardized.width >= minimumSelectionPoints,
              standardized.height >= minimumSelectionPoints else { return nil }
        return CGRect(
            x: standardized.origin.x,
            y: primaryScreenHeight - standardized.maxY,
            width: standardized.width,
            height: standardized.height
        )
    }
}

/// Machine-local screenshot preferences (installed third-party apps vary per Mac).
@MainActor @Observable public final class MacScreenshotPreferences {
    public static let shared = MacScreenshotPreferences()

    private let defaults: UserDefaults
    private let toolKey: String
    private let customURLKey: String

    public var tool: MacScreenshotTool {
        didSet {
            guard tool != oldValue else { return }
            defaults.set(tool.rawValue, forKey: toolKey)
        }
    }

    public var customURLTemplate: String {
        didSet {
            guard customURLTemplate != oldValue else { return }
            defaults.set(customURLTemplate, forKey: customURLKey)
        }
    }

    public private(set) var installedExternalTools: Set<MacScreenshotTool> = []

    public init(defaults: UserDefaults = .standard,
                toolKey: String = "uPic.mac.screenshotTool",
                customURLKey: String = "uPic.mac.screenshotCustomURL") {
        self.defaults = defaults
        self.toolKey = toolKey
        self.customURLKey = customURLKey
        if let raw = defaults.string(forKey: toolKey), let saved = MacScreenshotTool(rawValue: raw) {
            self.tool = saved
        } else {
            self.tool = .area
        }
        self.customURLTemplate = defaults.string(forKey: customURLKey) ?? ""
        refreshInstalledTools()
    }

    public func refreshInstalledTools() {
        var found: Set<MacScreenshotTool> = []
        for candidate in MacScreenshotTool.allCases {
            guard let probe = candidate.installationProbeURL else { continue }
            if NSWorkspace.shared.urlForApplication(toOpen: probe) != nil {
                found.insert(candidate)
            }
        }
        installedExternalTools = found
    }

    public func isInstalled(_ tool: MacScreenshotTool) -> Bool {
        switch tool {
        case .area, .systemPicker:
            return true
        case .customURL:
            guard let url = tool.launchURL(customTemplate: customURLTemplate) else { return false }
            return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        case .cleanShotX, .shottr, .longshot, .screenFloat:
            return installedExternalTools.contains(tool)
        }
    }

    public func currentLaunchURL() -> URL? {
        tool.launchURL(customTemplate: customURLTemplate)
    }

    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }
}

struct MacScreenshotSettingsControl: View {
    @State private var preferences = MacScreenshotPreferences.shared
    @State private var hasScreenPermission = MacScreenshotPreferences.hasScreenRecordingPermission()
    @State private var copiedCallback = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(L10n.tr("截图方式"))
                    .foregroundStyle(.primary)
                Spacer(minLength: 16)
                Picker(L10n.tr("截图方式"), selection: Binding(
                    get: { preferences.tool },
                    set: { preferences.tool = $0 }
                )) {
                    Section(L10n.tr("内置")) {
                        Text(MacScreenshotTool.area.title).tag(MacScreenshotTool.area)
                        Text(MacScreenshotTool.systemPicker.title).tag(MacScreenshotTool.systemPicker)
                    }
                    Section(L10n.tr("第三方截图工具")) {
                        Text(MacScreenshotTool.cleanShotX.title).tag(MacScreenshotTool.cleanShotX)
                        Text(MacScreenshotTool.shottr.title).tag(MacScreenshotTool.shottr)
                        Text(MacScreenshotTool.longshot.title).tag(MacScreenshotTool.longshot)
                        Text(MacScreenshotTool.screenFloat.title).tag(MacScreenshotTool.screenFloat)
                        Text(MacScreenshotTool.customURL.title).tag(MacScreenshotTool.customURL)
                    }
                }
                .labelsHidden()
                .frame(width: 210, alignment: .trailing)
                .accessibilityIdentifier("settings.screenshot.tool")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if preferences.tool == .area {
                Divider().padding(.leading, 16)
                HStack(spacing: 10) {
                    Text(L10n.tr("屏幕录制权限"))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    if hasScreenPermission {
                        MacMetadataPill(text: L10n.tr("已授权"), tint: .green, prominent: true)
                    } else {
                        MacMetadataPill(text: L10n.tr("需授权"), tint: .orange, prominent: true)
                        Button(L10n.tr("前往系统设置…")) {
                            _ = MacScreenshotPreferences.requestScreenRecordingPermission()
                            MacScreenshotPreferences.openScreenRecordingSettings()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else if preferences.tool.installationProbeURL != nil {
                Divider().padding(.leading, 16)
                HStack(spacing: 10) {
                    Text(L10n.tr("应用状态"))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    if preferences.isInstalled(preferences.tool) {
                        MacMetadataPill(text: L10n.tr("已安装"), tint: .green, prominent: true)
                    } else {
                        MacMetadataPill(text: L10n.tr("未检测到此应用"), tint: .orange, prominent: true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else if preferences.tool == .customURL {
                Divider().padding(.leading, 16)
                VStack(alignment: .leading, spacing: 10) {
                    TextField(
                        "shortcuts://run-shortcut?name=...",
                        text: Binding(
                            get: { preferences.customURLTemplate },
                            set: { preferences.customURLTemplate = $0 }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .accessibilityIdentifier("settings.screenshot.customURL")

                    HStack(spacing: 8) {
                        Text(L10n.tr("回调地址："))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("upic://x-callback-url/acceptSnip")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button(copiedCallback ? L10n.tr("已复制") : L10n.tr("复制")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(MacScreenshotCallback.successURLString(source: "custom"), forType: .string)
                            copiedCallback = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedCallback = false
                            }
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            Divider().padding(.leading, 16)
            Text(L10n.tr("其他无 URL Scheme 的截图工具（如 1Capture、PixPin、iShot、Snipaste）在截图复制后，可直接按全局“粘贴并上传”快捷键上传。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .onAppear { refreshRuntimeState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshRuntimeState()
        }
    }

    private func refreshRuntimeState() {
        preferences.refreshInstalledTools()
        hasScreenPermission = MacScreenshotPreferences.hasScreenRecordingPermission()
    }
}
#endif
