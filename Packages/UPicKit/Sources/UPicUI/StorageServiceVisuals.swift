import SwiftUI
import UPicLocalization
import UPicDomain

/// A display-only projection for system integrations such as Shortcuts.
/// The destination's configuration and credentials never leave this function.
public func storageServiceDisplayName(for destination: Destination, pluginName: String? = nil, plugin: PluginPackage? = nil) -> String {
    StorageService.identify(destination, pluginName: pluginName, plugin: plugin).name
}

/// Presentation aliases identify brands that share one upload plugin. The
/// plugin's language resources own its name, description, and configuration copy.
struct StorageService: Identifiable, Hashable {
    let id: String
    let pluginID: String
    let name: String
    let subtitle: String
    let brand: String?
    static let presentationKey = "_upic.storageService"
    static var presets: [StorageService] { [
        .init(id: "r2", pluginID: "app.upic.s3", name: "Cloudflare R2", subtitle: L10n.tr("连接 R2 存储桶与自定义域名"), brand: "cloudflare"),
        .init(id: "amazon", pluginID: "app.upic.s3", name: "Amazon S3", subtitle: L10n.tr("AWS 对象存储"), brand: "amazon"),
        .init(id: "minio", pluginID: "app.upic.s3", name: "MinIO", subtitle: L10n.tr("连接自建对象存储"), brand: "minio"),
        .init(id: "s3", pluginID: "app.upic.s3", name: L10n.tr("其他 S3 兼容服务"), subtitle: "", brand: "s3"),
        .init(id: "oss", pluginID: "app.upic.oss", name: L10n.tr("阿里云 OSS"), subtitle: "", brand: "alibabacloud"),
        .init(id: "cos", pluginID: "app.upic.cos", name: L10n.tr("腾讯云 COS"), subtitle: "", brand: "tencent"),
        .init(id: "qiniu", pluginID: "app.upic.qiniu", name: L10n.tr("七牛云 Kodo"), subtitle: "", brand: "qiniu"),
        .init(id: "github", pluginID: "app.upic.github", name: "GitHub", subtitle: "", brand: "github"),
        .init(id: "imgur", pluginID: "app.upic.imgur", name: "Imgur", subtitle: "", brand: "imgur"),
        .init(id: "lsky", pluginID: "app.upic.lsky", name: L10n.tr("兰空图床（Lsky Pro）"), subtitle: "", brand: "lsky"),
        .init(id: "see", pluginID: "app.upic.see", name: "S.EE", subtitle: "", brand: "see"),
        .init(id: "webdav", pluginID: "app.upic.webdav", name: "WebDAV", subtitle: "", brand: "webdav"),
        .init(id: "custom-http", pluginID: "app.upic.custom-http", name: L10n.tr("自定义 HTTP"), subtitle: "", brand: "custom-http")
    ] }
    var badgeVisual: StorageBrandAssets.BadgeVisual? {
        brand.flatMap { StorageBrandAssets.badges[$0] }
    }
    var accentColor: Color {
        if let badgeVisual {
            return Color(red: badgeVisual.red, green: badgeVisual.green, blue: badgeVisual.blue)
        }
        return pluginID == "app.upic.s3" ? UPicTheme.brandAzure : .secondary
    }
    var fallbackSymbol: String {
        if let badgeVisual { return badgeVisual.symbol }
        return pluginID == "app.upic.s3" ? "externaldrive.connected.to.line.below" : "puzzlepiece.extension"
    }
    private func displayed(using plugin: PluginPackage?, fallbackName: String? = nil) -> StorageService {
        // R2, Amazon S3 and MinIO are distinct product aliases for the S3 plugin.
        if pluginID == "app.upic.s3" && id != "s3" { return self }
        guard let manifest = plugin?.localizedManifest() else {
            return .init(id: id, pluginID: pluginID, name: fallbackName ?? name, subtitle: subtitle, brand: brand)
        }
        return .init(id: id, pluginID: pluginID, name: manifest.name, subtitle: manifest.description, brand: brand)
    }
    static func available(in plugins: [PluginPackage]) -> [StorageService] {
        let orderedPlugins = PluginDisplayOrder.sorted(plugins)
        let presetsByPluginID = Dictionary(grouping: presets, by: \.pluginID)
        var result: [StorageService] = []
        var seenPluginIDs = Set<String>()
        for plugin in orderedPlugins where seenPluginIDs.insert(plugin.manifest.id).inserted {
            if let pluginPresets = presetsByPluginID[plugin.manifest.id], !pluginPresets.isEmpty {
                result += pluginPresets.map { $0.displayed(using: plugin) }
            } else {
                result.append(identify(plugin))
            }
        }
        return result
    }
    static func identify(_ destination: Destination, pluginName: String? = nil, plugin: PluginPackage? = nil) -> StorageService {
        if let saved = destination.configuration[presentationKey],
           let preset = presets.first(where: { $0.id == saved && $0.pluginID == destination.pluginID }) {
            return preset.displayed(using: plugin, fallbackName: pluginName)
        }
        if destination.pluginID == "app.upic.s3" {
            let host = URL(string: destination.configuration["endpoint"] ?? "")?.host?.lowercased() ?? ""
            let id = host.hasSuffix(".r2.cloudflarestorage.com") ? "r2" : host.hasSuffix(".amazonaws.com") || host.hasSuffix(".amazonaws.com.cn") ? "amazon" : host.contains("minio") ? "minio" : "s3"
            return presets.first { $0.id == id }!.displayed(using: plugin, fallbackName: pluginName)
        }
        let service = presets.first { $0.pluginID == destination.pluginID } ?? .init(id: destination.pluginID,
            pluginID: destination.pluginID, name: pluginName ?? L10n.tr("第三方存储服务"), subtitle: L10n.tr("通过插件连接"), brand: nil)
        return service.displayed(using: plugin, fallbackName: pluginName)
    }
    static func identify(_ plugin: PluginPackage) -> StorageService {
        let manifest = plugin.localizedManifest()
        let brand = manifest.id == "app.upic.s3" ? "s3" : presets.first { $0.pluginID == manifest.id }?.brand
        return .init(id: manifest.id, pluginID: manifest.id, name: manifest.name, subtitle: manifest.description, brand: brand)
    }

    func destinationSubtitle(for destination: Destination, state: ConfigurationState) -> String {
        let matchesServiceName = destination.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveCompare(name) == .orderedSame
        if state != .ready {
            return matchesServiceName ? state.label : "\(name) · \(state.label)"
        }
        if let address = destination.configuration["publicBaseURL"],
           let host = URL(string: address)?.host, !host.isEmpty {
            return matchesServiceName ? host : "\(name) · \(host)"
        }
        if matchesServiceName,
           let endpoint = destination.configuration["endpoint"],
           let host = URL(string: endpoint)?.host, !host.isEmpty {
            return host
        }
        return name
    }
}

struct StorageServiceIcon: View {
    let service: StorageService
    var size: CGFloat = 40
    var body: some View {
        Group {
            if let brand = service.brand, let data = StorageBrandAssets.png[brand] {
                #if os(macOS)
                if let image = NSImage(data: data) { Image(nsImage: image).resizable().scaledToFit() }
                #else
                if let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFit() }
                #endif
            } else if let badge = service.badgeVisual {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(Color(red: badge.red, green: badge.green, blue: badge.blue).gradient)
                    Image(systemName: badge.symbol)
                        .font(.system(size: size * 0.44, weight: .semibold))
                        .foregroundStyle(.white)
                }
            } else {
                Image(systemName: service.fallbackSymbol)
                    .font(.system(size: size * 0.48, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .padding(size * 0.08)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ServiceIdentity: View {
    let service: StorageService
    var title: String?
    var subtitle: String?
    var body: some View {
        HStack(spacing: 12) {
            StorageServiceIcon(service: service)
            VStack(alignment: .leading, spacing: 4) {
                Text(title ?? service.name).font(.headline).foregroundStyle(.primary)
                Text(subtitle ?? service.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// Single source of truth for presentation-specific field visibility and
/// conditional requirements shared between readiness checks and forms.
enum DestinationFieldPolicy {
    static func visibleConnectionFields(for plugin: PluginPackage?, service: StorageService?,
                                        values: [String: String]) -> [PluginField] {
        (plugin?.localizedManifest().fields ?? []).filter {
            $0.type != .secret && !($0.id == "region" && service?.id == "r2" && values["region"] == "auto")
        }
    }

    static func visibleSecretFields(for plugin: PluginPackage?, pluginID: String,
                                    values: [String: String]) -> [PluginField] {
        (plugin?.localizedManifest().fields ?? []).filter { field in
            isActiveSecretField(field, pluginID: pluginID, configuration: values)
        }
    }

    static func isActiveSecretField(_ field: PluginField, pluginID: String,
                                    configuration: [String: String]) -> Bool {
        guard field.type == .secret else { return false }
        if pluginID == "app.upic.imgur" {
            return field.id == (configuration["authMode"] == "accessToken" ? "accessToken" : "clientID")
        }
        return true
    }

    static func isFieldRequired(_ field: PluginField, pluginID: String,
                                configuration: [String: String]) -> Bool {
        if field.required { return true }
        return pluginID == "app.upic.imgur" && isActiveSecretField(field, pluginID: pluginID, configuration: configuration)
    }
}
