import UPicLocalization
import Foundation
import UniformTypeIdentifiers
import UPicDomain
import UPicPlugins

public extension UTType {
    static let upicPluginIdentifier = "app.upic.plugin-package"

    /// Strict uniform type for `.upicplugin` packages. Prefers the app-exported
    /// `app.upic.plugin-package` declaration when its extension is registered,
    /// falling back to a `.upicplugin` filename-extension type conforming to
    /// `.zip` in test bundles without an app Info.plist.
    static var upicPlugin: UTType {
        let exported = UTType(exportedAs: upicPluginIdentifier, conformingTo: .zip)
        if exported.preferredFilenameExtension?.lowercased() == PluginPackageFormat.fileExtension,
           exported.conforms(to: .zip) {
            return exported
        }
        return UTType(filenameExtension: PluginPackageFormat.fileExtension, conformingTo: .zip) ?? exported
    }
}

enum PluginPackageFormat {
    static let fileExtension = "upicplugin"

    static func isLocalPackageFile(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == fileExtension
    }

    static func validatedRemotePackageURL(_ rawValue: String) -> URL? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = try? PluginNetworkPolicy.securePackageURL(trimmed),
              !url.hasDirectoryPath,
              url.pathExtension.lowercased() == fileExtension else {
            return nil
        }
        return url
    }
}

/// User-selected recovery target, shared by file and URL installation. Identity
/// validation is performed by the catalog on the same snapshot it later installs.
struct PluginRepairTarget: Equatable, Sendable {
    let id: String
    let version: String
    let name: String

    static func canReinstall(for reason: PluginFailure) -> Bool {
        switch reason {
        case .requiresHostVersion, .unsupportedCapabilities: false
        default: true
        }
    }

    var instruction: String { L10n.tr("请选择“\(name)”版本 \(version) 的原始 .upicplugin 插件包。其他版本不能恢复已有任务使用的文件。") }

    func install(from url: URL, catalog: PluginCatalog) async throws -> PluginPackage {
        try await catalog.install(from: url, expectedID: id, expectedVersion: version)
    }

    func completionMessage(trusted: Bool, enabled: Bool) -> String {
        switch (trusted, enabled) {
        case (false, true):
            L10n.tr("已恢复“\(name)”版本 \(version)。请核对权限后信任此版本。")
        case (false, false):
            L10n.tr("已恢复“\(name)”版本 \(version)。请核对权限后信任此版本。插件仍处于停用状态。")
        case (true, false):
            L10n.tr("已恢复“\(name)”版本 \(version)。插件仍处于停用状态，已有任务的原有授权保持不变。")
        case (true, true):
            L10n.tr("已恢复“\(name)”版本 \(version)。原有授权保持不变，请返回上传页查看原任务状态。")
        }
    }

    func failureMessage(_ error: any Error) -> String {
        switch error as? PluginFailure {
        case .unexpectedPlugin:
            return L10n.tr("所选安装包不是“\(name)”。请选择该插件版本 \(version) 的原始包。")
        case .unexpectedVersion:
            return L10n.tr("所选安装包不是版本 \(version)。请选择“\(name)”版本 \(version) 的原始包。")
        case .alreadyInstalled:
            return L10n.tr("此文件不是版本 \(version) 的原始安装包，无法用于修复。请重新下载原包，或联系发布者获取新版。")
        case .unsupportedArchive, .invalidPackage, .changedPackage:
            return L10n.tr("未能读取完整的插件包。请从原发布者重新下载“\(name)”版本 \(version) 的原始 .upicplugin 插件包。")
        case .requiresHostVersion:
            return error.localizedDescription
        case .unsupportedCapabilities:
            return L10n.tr("此插件需要更新版本的 uPic。请更新 uPic 后，再恢复版本 \(version)。")
        case .networkDenied:
            return L10n.tr("无法从此地址下载插件。请使用发布者提供的 HTTPS 直达下载地址，或从文件选择原包。")
        case .resourceLimit:
            return L10n.tr("安装包超过大小限制。请向发布者获取完整且符合要求的版本 \(version) 安装包。")
        default:
            return L10n.tr("未能恢复“\(name)”版本 \(version)。请确认文件可读取、设备空间充足后重试。")
        }
    }
}

/// The review has two persisted outcomes: trust in this immutable version and
/// consent to the active update source. A deferred source is not a failed review.
enum PluginReviewAuthorization {
    enum Outcome: Equatable {
        case complete, updateSourceDeferred, updateSourceNeedsRetry

        func message(version: String) -> String {
            switch self {
            case .complete: L10n.tr("已信任版本 \(version)")
            case .updateSourceDeferred: L10n.tr("已信任版本 \(version)。启用并切换到此版本后，可在插件详情中确认更新来源。")
            case .updateSourceNeedsRetry: L10n.tr("已信任版本 \(version)，但暂时无法保存更新来源，请重试。")
            }
        }
    }

    static func declaredUpdateSource(_ plugin: PluginPackage) -> PluginUpdateSource? {
        guard let indexURL = plugin.manifest.updateURL else { return nil }
        return PluginUpdateSource(pluginID: plugin.manifest.id, indexURL: indexURL)
    }

    static func authorizeVersion(_ plugin: PluginPackage, catalog: PluginCatalog) async throws -> Outcome {
        // This also applies the catalog's existing first-source and revocation
        // rules. The UI must never switch versions to make source consent pass.
        try await catalog.setTrusted(plugin, trusted: true)
        guard let source = declaredUpdateSource(plugin) else { return .complete }
        do {
            if try await catalog.updateSource(for: plugin.manifest.id) == source { return .complete }
            guard try await catalog.isEnabled(for: plugin.manifest.id) else { return .updateSourceDeferred }
            let current = try await catalog.package(id: plugin.manifest.id)
            guard current.manifest.version == plugin.manifest.version else { return .updateSourceDeferred }
            try await authorizeUpdateSource(plugin, catalog: catalog)
            return .complete
        } catch {
            return .updateSourceNeedsRetry
        }
    }

    /// Only the explicit "use this version" path may change a manual pin.
    /// Ordinary version/source consent continues to leave selection untouched.
    static func authorizeAndSelectVersion(_ plugin: PluginPackage, catalog: PluginCatalog) async throws -> Outcome {
        try await catalog.setTrusted(plugin, trusted: true)
        _ = try await catalog.setSelectedVersion(for: plugin.manifest.id, version: plugin.manifest.version)
        guard declaredUpdateSource(plugin) != nil else { return .complete }
        do {
            guard try await catalog.isEnabled(for: plugin.manifest.id) else { return .updateSourceDeferred }
            try await authorizeUpdateSource(plugin, catalog: catalog)
            return .complete
        } catch { return .updateSourceNeedsRetry }
    }

    static func selectionMessage(version: String, enabled: Bool, outcome: Outcome) -> String {
        switch (enabled, outcome) {
        case (true, .complete):
            L10n.tr("新上传将使用版本 \(version)，自动更新已关闭。已有任务不受影响。")
        case (true, .updateSourceDeferred):
            L10n.tr("新上传将使用版本 \(version)，自动更新已关闭。启用后可在详情中确认更新来源。")
        case (true, .updateSourceNeedsRetry):
            L10n.tr("新上传将使用版本 \(version)，自动更新已关闭。更新来源未保存，请在详情中重试。")
        case (false, .complete):
            L10n.tr("已选择版本 \(version)，插件仍处于停用状态，自动更新保持关闭。")
        case (false, .updateSourceDeferred):
            L10n.tr("已选择版本 \(version)，插件仍处于停用状态。启用后可在详情中确认更新来源。")
        case (false, .updateSourceNeedsRetry):
            L10n.tr("已选择版本 \(version)，插件仍处于停用状态。更新来源未保存，请在详情中重试。")
        }
    }

    static func authorizeUpdateSource(_ plugin: PluginPackage, catalog: PluginCatalog) async throws {
        guard let source = declaredUpdateSource(plugin), try await catalog.isTrusted(plugin) else {
            throw UPicError.message(L10n.tr("请先审核并信任此插件版本。"))
        }
        let current = try await catalog.package(id: plugin.manifest.id)
        guard current.manifest.version == plugin.manifest.version else {
            throw UPicError.message(L10n.tr("当前使用的是版本 \(current.manifest.version)，更新来源保持不变。"))
        }
        try await catalog.trustUpdateSource(source)
    }
}

enum PluginUpdateBadgeCopy {
    static func badgeText(for count: Int) -> String {
        count > 99 ? "99+" : "\(count)"
    }

    static func attentionSummary(count: Int) -> String {
        guard count > 0 else { return "" }
        if count == 1 {
            return L10n.tr("1 个插件有可用更新或待确认")
        }
        return L10n.tr("\(count) 个插件有可用更新或待确认")
    }
}
