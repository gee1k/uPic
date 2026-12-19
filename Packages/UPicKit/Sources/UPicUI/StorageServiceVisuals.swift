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
struct StorageService: Identifiable, Hashable, Sendable {
    let id: String
    let pluginID: String
    let name: String
    let subtitle: String
    let brand: String?
    let preset: PluginPreset?
    static let presentationKey = "_upic.storageService"

    init(id: String, pluginID: String, name: String, subtitle: String, brand: String?, preset: PluginPreset? = nil) {
        self.id = id; self.pluginID = pluginID; self.name = name
        self.subtitle = subtitle; self.brand = brand; self.preset = preset
    }

    private struct PresetTable: Sendable {
        let language: String
        let presets: [StorageService]
        let byID: [String: StorageService]
        let firstByPluginID: [String: StorageService]
        let groupedByPluginID: [String: [StorageService]]
    }

    private final class PresetCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: PresetTable?

        func current() -> PresetTable {
            let language = L10n.language
            return lock.withLock {
                if let cached, cached.language == language {
                    return cached
                }
                let built = Self.build(for: language)
                cached = built
                return built
            }
        }

        private static func build(for language: String) -> PresetTable {
            let list: [StorageService] = [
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
            ]
            var byID: [String: StorageService] = [:]
            byID.reserveCapacity(list.count)
            var firstByPluginID: [String: StorageService] = [:]
            firstByPluginID.reserveCapacity(list.count)
            var groupedByPluginID: [String: [StorageService]] = [:]
            for preset in list {
                byID[preset.id] = preset
                if firstByPluginID[preset.pluginID] == nil {
                    firstByPluginID[preset.pluginID] = preset
                }
                groupedByPluginID[preset.pluginID, default: []].append(preset)
            }
            return PresetTable(
                language: language,
                presets: list,
                byID: byID,
                firstByPluginID: firstByPluginID,
                groupedByPluginID: groupedByPluginID
            )
        }
    }

    private static let presetCache = PresetCache()

    static var presets: [StorageService] {
        presetCache.current().presets
    }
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
    private func displayed(using manifest: PluginManifest?, fallbackName: String? = nil) -> StorageService {
        // R2, Amazon S3 and MinIO are distinct product aliases for the S3 plugin.
        if pluginID == "app.upic.s3" && id != "s3" { return self }
        guard let manifest else {
            return .init(id: id, pluginID: pluginID, name: fallbackName ?? name, subtitle: subtitle, brand: brand)
        }
        return .init(id: id, pluginID: pluginID, name: manifest.name, subtitle: manifest.description, brand: brand)
    }
    private func displayed(using plugin: PluginPackage?, fallbackName: String? = nil) -> StorageService {
        if pluginID == "app.upic.s3" && id != "s3" { return self }
        return displayed(using: plugin?.localizedManifest(), fallbackName: fallbackName)
    }
    private static func fromPreset(_ preset: PluginPreset, in manifest: PluginManifest, table: PresetTable) -> StorageService {
        let fallbackBrand = table.byID[preset.id]?.brand ?? table.firstByPluginID[manifest.id]?.brand
        let subtitle = (preset.subtitle?.isEmpty == false ? preset.subtitle : nil) ?? manifest.description
        return .init(
            id: preset.id,
            pluginID: manifest.id,
            name: preset.name,
            subtitle: subtitle,
            brand: preset.brand ?? fallbackBrand,
            preset: preset
        )
    }

    private static func matchDeclaredPreset(
        for destination: Destination,
        in manifest: PluginManifest
    ) -> PluginPreset? {
        guard let presets = manifest.presets, !presets.isEmpty else { return nil }
        if let saved = destination.configuration[presentationKey],
           let matched = presets.first(where: { $0.id == saved }) {
            return matched
        }
        let endpointField = manifest.endpointFields.first ?? "endpoint"
        let host = URL(string: destination.configuration[endpointField] ?? "")?.host?.lowercased() ?? ""
        if !host.isEmpty {
            if let suffixMatch = presets.first(where: { preset in
                (preset.matchHostSuffixes ?? []).contains { host.hasSuffix($0) }
            }) {
                return suffixMatch
            }
            if let containsMatch = presets.first(where: { preset in
                (preset.matchHostContains ?? []).contains { host.contains($0) }
            }) {
                return containsMatch
            }
        }
        return presets.first(where: { ($0.matchHostSuffixes ?? []).isEmpty && ($0.matchHostContains ?? []).isEmpty })
            ?? presets.last
    }

    static func available(in plugins: [PluginPackage]) -> [StorageService] {
        let orderedPlugins = PluginDisplayOrder.sorted(plugins)
        let table = presetCache.current()
        let presetsByPluginID = table.groupedByPluginID
        var result: [StorageService] = []
        var seenPluginIDs = Set<String>()
        for plugin in orderedPlugins where seenPluginIDs.insert(plugin.manifest.id).inserted {
            let localized = plugin.localizedManifest()
            if let declaredPresets = localized.presets, !declaredPresets.isEmpty {
                result += declaredPresets.map { fromPreset($0, in: localized, table: table) }
            } else if let pluginPresets = presetsByPluginID[plugin.manifest.id], !pluginPresets.isEmpty {
                result += pluginPresets.map { $0.displayed(using: localized) }
            } else {
                result.append(identify(plugin))
            }
        }
        return result
    }
    private static func resolveBaseService(for destination: Destination, pluginName: String?, table: PresetTable) -> StorageService {
        if let saved = destination.configuration[presentationKey],
           let preset = table.byID[saved], preset.pluginID == destination.pluginID {
            return preset
        }
        if destination.pluginID == "app.upic.s3" {
            let host = URL(string: destination.configuration["endpoint"] ?? "")?.host?.lowercased() ?? ""
            let id = host.hasSuffix(".r2.cloudflarestorage.com") ? "r2" : host.hasSuffix(".amazonaws.com") || host.hasSuffix(".amazonaws.com.cn") ? "amazon" : host.contains("minio") ? "minio" : "s3"
            return table.byID[id]!
        }
        return table.firstByPluginID[destination.pluginID] ?? .init(
            id: destination.pluginID,
            pluginID: destination.pluginID,
            name: pluginName ?? L10n.tr("第三方存储服务"),
            subtitle: L10n.tr("通过插件连接"),
            brand: nil
        )
    }
    static func identify(_ destination: Destination, pluginName: String? = nil, plugin: PluginPackage? = nil) -> StorageService {
        identify(destination, pluginName: pluginName, localizedManifest: plugin?.localizedManifest())
    }
    static func identify(_ destination: Destination, pluginName: String? = nil, localizedManifest: PluginManifest?) -> StorageService {
        let table = presetCache.current()
        if let manifest = localizedManifest,
           let matchedPreset = matchDeclaredPreset(for: destination, in: manifest) {
            return fromPreset(matchedPreset, in: manifest, table: table)
        }
        return resolveBaseService(for: destination, pluginName: pluginName, table: table)
            .displayed(using: localizedManifest, fallbackName: pluginName)
    }
    static func identify(_ plugin: PluginPackage) -> StorageService {
        let manifest = plugin.localizedManifest()
        let table = presetCache.current()
        let brand = manifest.id == "app.upic.s3" ? "s3" : table.firstByPluginID[manifest.id]?.brand
        return .init(id: manifest.id, pluginID: manifest.id, name: manifest.name, subtitle: manifest.description, brand: brand)
    }

    private static func configuredHost(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let host = URL(string: trimmed)?.host, !host.isEmpty {
            return host
        }
        if !trimmed.contains("://"),
           let host = URL(string: "https://\(trimmed)")?.host, !host.isEmpty {
            return host
        }
        return nil
    }

    func destinationSubtitle(for destination: Destination, state: ConfigurationState) -> String {
        let matchesServiceName = destination.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveCompare(name) == .orderedSame
        if state != .ready {
            return matchesServiceName ? state.label : "\(name) · \(state.label)"
        }
        if let host = Self.configuredHost(from: destination.configuration["publicBaseURL"]) {
            return matchesServiceName ? host : "\(name) · \(host)"
        }
        if let host = Self.configuredHost(from: destination.configuration["customBaseURL"]) {
            return matchesServiceName ? host : "\(name) · \(host)"
        }
        if let owner = destination.configuration["owner"]?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty,
           let repo = destination.configuration["repo"]?.trimmingCharacters(in: .whitespacesAndNewlines), !repo.isEmpty {
            let repoSlug = "\(owner)/\(repo)"
            return matchesServiceName ? repoSlug : "\(name) · \(repoSlug)"
        }
        if let host = Self.configuredHost(from: destination.configuration["domain"]) {
            return matchesServiceName ? host : "\(name) · \(host)"
        }
        if let host = Self.configuredHost(from: destination.configuration["endpoint"]) {
            return matchesServiceName ? host : "\(name) · \(host)"
        }
        return matchesServiceName ? state.label : name
    }
}

struct StorageServiceIcon: View {
    private static var cachedBrandImages: [String: Image] = [:]

    static func cachedBrandImage(for brand: String) -> Image? {
        if let cached = cachedBrandImages[brand] {
            return cached
        }
        guard let data = StorageBrandAssets.png[brand] else { return nil }
        #if os(macOS)
        guard let image = NSImage(data: data) else { return nil }
        let rendered = Image(nsImage: image)
        #else
        guard let image = UIImage(data: data) else { return nil }
        let rendered = Image(uiImage: image)
        #endif
        cachedBrandImages[brand] = rendered
        return rendered
    }

    let service: StorageService
    var size: CGFloat = 40
    var body: some View {
        Group {
            if let brand = service.brand, let image = Self.cachedBrandImage(for: brand) {
                image.resizable().scaledToFit()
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
        guard let manifest = plugin?.localizedManifest() else { return [] }
        let fields = PluginEndpointComposerEngine.effectiveFields(for: manifest, preset: service?.preset)
        return visibleConnectionFields(for: fields, service: service, values: values)
    }

    static func visibleConnectionFields(for fields: [PluginField], service: StorageService?,
                                        values: [String: String]) -> [PluginField] {
        fields.filter { field in
            guard field.type != .secret else { return false }
            if let preset = service?.preset {
                if PluginEndpointComposerEngine.isFieldHiddenByPreset(field, preset: preset, values: values) {
                    return false
                }
            } else if field.id == "region" && service?.id == "r2" && values["region"] == "auto" {
                return false
            }
            if service?.pluginID == "app.upic.custom-http", values["bodyMode"] == "binary",
               field.id == "fileField" || field.id == "extraFieldsJSON" {
                return false
            }
            if service?.pluginID == "app.upic.imgur" {
                let albumMode = values["albumMode"] ?? "none"
                if albumMode == "title", (values["authMode"] ?? "clientID") == "clientID",
                   field.id == "album" || field.id == "albumPrivacy" { return false }
                if field.id == "album" {
                    return albumMode == "id" || albumMode == "title"
                }
                if field.id == "albumPrivacy" {
                    return albumMode == "title"
                }
            }
            return true
        }
    }

    static func visibleSecretFields(for plugin: PluginPackage?, pluginID: String,
                                    values: [String: String]) -> [PluginField] {
        visibleSecretFields(for: plugin?.localizedManifest().fields ?? [], pluginID: pluginID, values: values)
    }

    static func visibleSecretFields(for fields: [PluginField], pluginID: String,
                                    values: [String: String]) -> [PluginField] {
        fields.filter { field in
            isActiveSecretField(field, pluginID: pluginID, configuration: values)
        }
    }

    static func isActiveSecretField(_ field: PluginField, pluginID: String,
                                    configuration: [String: String]) -> Bool {
        guard field.type == .secret else { return false }
        if pluginID == "app.upic.imgur" {
            switch configuration["authMode"] {
            case "accessToken":
                return field.id == "accessToken"
            case "refreshToken":
                return field.id == "clientID" || field.id == "clientSecret" || field.id == "refreshToken"
            default:
                return field.id == "clientID"
            }
        }
        return true
    }

    static func isFieldRequired(_ field: PluginField, pluginID: String,
                                configuration: [String: String]) -> Bool {
        if field.required { return true }
        if pluginID == "app.upic.imgur" {
            if isActiveSecretField(field, pluginID: pluginID, configuration: configuration) {
                return true
            }
            if field.id == "album" {
                let albumMode = configuration["albumMode"] ?? "none"
                return albumMode == "id" || albumMode == "title"
            }
        }
        return false
    }

    static func fieldHelp(for field: PluginField, service: StorageService?, splitEndpoint: Bool) -> String? {
        if service?.preset != nil {
            return field.help?.isEmpty == true ? nil : field.help
        }
        guard service?.pluginID == "app.upic.s3", let serviceID = service?.id else {
            return field.help?.isEmpty == true ? nil : field.help
        }
        switch (serviceID, field.id) {
        case ("r2", "endpoint") where splitEndpoint:
            return L10n.tr("从 R2 控制台复制 S3 API 地址，不需要附加存储桶名称。")
        case ("r2", "endpoint"):
            return L10n.tr("从 R2 控制台复制包含存储桶的 S3 API 地址。")
        case ("r2", "region"):
            return L10n.tr("Cloudflare R2 通常填写 auto。")
        case ("r2", "publicBaseURL"):
            return L10n.tr("公开访问或自定义域名（支持 HTTP/HTTPS）。")
        case ("minio", "endpoint") where splitEndpoint:
            return L10n.tr("填写 MinIO 的 S3 API 地址（非管理控制台地址）。")
        case ("minio", "endpoint"):
            return L10n.tr("填写包含存储桶的 MinIO S3 API 地址。")
        case ("minio", "region"):
            return L10n.tr("区域需与 MinIO 服务端配置一致。")
        case ("minio", "publicBaseURL"):
            return L10n.tr("公开访问或 CDN 地址（支持 HTTP/HTTPS）。")
        case ("amazon", "endpoint"):
            return L10n.tr("包含存储桶与区域的访问地址。")
        case ("amazon", "region"):
            return L10n.tr("填写存储桶所在的 AWS 区域（如 us-east-1）。")
        case ("amazon", "publicBaseURL"):
            return L10n.tr("公开访问或 CDN 地址（支持 HTTP/HTTPS）。")
        case ("s3", "endpoint"):
            return L10n.tr("包含存储桶的 S3 API 地址（支持 HTTP/HTTPS）。")
        case ("s3", "region"):
            return L10n.tr("填写服务端配置的存储区域。")
        case ("s3", "publicBaseURL"):
            return L10n.tr("公开访问或 CDN 地址（支持 HTTP/HTTPS）。")
        default:
            return field.help?.isEmpty == true ? nil : field.help
        }
    }

    static func fieldPlaceholder(for field: PluginField, service: StorageService?) -> String? {
        if service?.preset != nil {
            return field.placeholder
        }
        guard service?.pluginID == "app.upic.s3", let serviceID = service?.id else {
            return field.placeholder
        }
        switch (serviceID, field.id) {
        case ("r2", "endpoint"):
            return "https://account-id.r2.cloudflarestorage.com/my-bucket"
        case ("r2", "region"):
            return "auto"
        case ("minio", "endpoint"):
            return "https://minio.example.com/my-bucket"
        case ("minio", "region"):
            return "us-east-1"
        case ("amazon", "endpoint"):
            return "https://my-bucket.s3.us-east-1.amazonaws.com"
        case ("amazon", "region"):
            return "us-east-1"
        case ("s3", "endpoint"):
            return "https://s3.example.com/my-bucket"
        case ("s3", "region"):
            return "us-east-1"
        default:
            return field.placeholder
        }
    }
}
