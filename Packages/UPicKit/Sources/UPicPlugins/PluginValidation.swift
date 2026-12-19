import UPicLocalization
import Foundation
import CryptoKit
import Darwin
import UPicDomain

public enum PluginFailure: LocalizedError, Equatable, Sendable {
    case invalidPackage(String), untrusted, changedPackage, notInstalled, alreadyInstalled
    case networkDenied, invalidRequest, executionFailed, interrupted, resourceLimit, unsupportedArchive
    case automaticUpdatesDisabled, disabled
    case unexpectedPlugin, unexpectedVersion
    case unsupportedProtocol(Int), unsupportedCapabilities([String])
    public var errorDescription: String? {
        switch self {
        case .invalidPackage(let reason): L10n.tr("插件包无效：\(reason)")
        case .untrusted: L10n.tr("请先在本机确认此插件的发布者和权限。")
        case .changedPackage: L10n.tr("插件内容已改变，请重新安装并确认信任。")
        case .notInstalled: L10n.tr("所需插件版本尚未安装。")
        case .alreadyInstalled: L10n.tr("此版本已安装，但内容不同。请发布新版本。")
        case .networkDenied: L10n.tr("插件请求的网络目标不在已授权范围内。")
        case .invalidRequest: L10n.tr("插件生成的上传请求不符合安全要求。")
        case .executionFailed: L10n.tr("插件执行失败，或返回结果无效。")
        case .interrupted: L10n.tr("插件执行已取消或超过时限。")
        case .resourceLimit: L10n.tr("插件超过内存或数据大小限制。")
        case .unsupportedArchive: L10n.tr("插件包（.upicplugin）格式不受支持或已损坏。")
        case .automaticUpdatesDisabled: L10n.tr("此插件的自动更新已关闭。")
        case .disabled: L10n.tr("此插件已停用，请先在插件设置中重新启用。")
        case .unexpectedPlugin: L10n.tr("所选安装包不是需要的插件，请重新选择。")
        case .unexpectedVersion: L10n.tr("所选安装包的版本不符合要求，请重新选择。")
        case .unsupportedProtocol(let version): L10n.tr("此插件需要更新版本的 uPic（格式版本 \(version)），请更新后重试。")
        case .unsupportedCapabilities(let capabilities): L10n.tr("此插件需要当前 uPic 尚未支持的功能（\(capabilities.joined(separator: L10n.tr("、")))），请更新 uPic 后重试。")
        }
    }
}

struct PluginVersion: Comparable, Equatable {
    let parts: [Int]
    init(_ value: String) throws {
        let strings = value.split(separator: ".", omittingEmptySubsequences: false)
        guard strings.count == 3, strings.allSatisfy({
            !$0.isEmpty && $0.count <= 9 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) &&
            ($0.count == 1 || $0.first != "0")
        }) else { throw PluginFailure.invalidPackage(L10n.tr("版本必须为 major.minor.patch")) }
        parts = strings.map { Int($0)! }
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

enum PackageValidation {
    static let maximumPackageBytes = 16 * 1024 * 1024
    static let maximumEntryBytes = 2 * 1024 * 1024
    static let maximumFiles = 128
    static func path(_ value: String) throws {
        let segments = value.split(separator: "/", omittingEmptySubsequences: false)
        guard !value.isEmpty, value.utf8.count <= 240, !value.contains("\\"),
              !value.contains(":"), !value.contains("%"),
              !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") })
        else { throw PluginFailure.invalidPackage(L10n.tr("不安全的包内路径")) }
    }
    static func manifest(_ manifest: PluginManifest) throws {
        guard manifest.id.range(of: "^[a-z0-9][a-z0-9.-]{1,79}$", options: .regularExpression) != nil,
              !manifest.id.contains(".."), !manifest.id.hasSuffix("."),
              !manifest.name.isEmpty, manifest.name.count <= 100,
              !manifest.publisher.isEmpty, manifest.publisher.count <= 100,
              manifest.description.count <= 4000,
              manifest.fields.count <= 64, manifest.allowedHosts.count <= 64,
              manifest.endpointFields.count <= 16 else { throw PluginFailure.invalidPackage(L10n.tr("插件清单无效或版本不受支持")) }
        try PluginHostCompatibility.validate(manifest)
        try PluginLocalizationValidation.declarations(manifest)
        _ = try PluginVersion(manifest.version)
        try path(manifest.entry)
        guard manifest.entry.hasSuffix(".js"), Set(manifest.fields.map(\.id)).count == manifest.fields.count,
              Set(manifest.endpointFields).count == manifest.endpointFields.count else {
            throw PluginFailure.invalidPackage(L10n.tr("脚本入口或表单字段无效"))
        }
        for field in manifest.fields {
            guard field.id.range(of: "^[A-Za-z][A-Za-z0-9_]{0,63}$", options: .regularExpression) != nil,
                  !field.label.isEmpty, field.label.count <= 100,
                  (field.options?.count ?? 0) <= 100 else { throw PluginFailure.invalidPackage(L10n.tr("表单字段无效")) }
            guard field.credentialRole == nil || field.type == .secret else {
                throw PluginFailure.invalidPackage(L10n.tr("credentialRole 只能用于 secret 字段"))
            }
            guard field.multiline == nil || field.type == .text || field.type == .secret else {
                throw PluginFailure.invalidPackage(L10n.tr("multiline 只能用于 text 或 secret 字段"))
            }
            if field.multiline == true {
                guard manifest.sdkVersion == 2, manifest.requiredCapabilities?.contains("config.multiline") == true else {
                    throw PluginFailure.invalidPackage(L10n.tr("多行字段需要声明 config.multiline 能力"))
                }
            }
            if let options = field.options {
                if field.type == .text && !options.isEmpty {
                    guard manifest.sdkVersion == 2, manifest.requiredCapabilities?.contains("config.presets") == true else {
                        throw PluginFailure.invalidPackage(L10n.tr("预设选项与多变体配置需要声明 config.presets 能力"))
                    }
                }
                if field.type == .text {
                    try validateOptions(options)
                }
            }
        }
        for id in manifest.endpointFields {
            guard manifest.fields.contains(where: { $0.id == id && $0.type == .text }) else {
                throw PluginFailure.invalidPackage(L10n.tr("endpointFields 必须引用文本配置字段"))
            }
        }
        if let composer = manifest.endpointComposer {
            guard manifest.sdkVersion == 2, manifest.requiredCapabilities?.contains("config.presets") == true else {
                throw PluginFailure.invalidPackage(L10n.tr("预设选项与多变体配置需要声明 config.presets 能力"))
            }
            try validateEndpointComposer(composer, manifest: manifest)
        }
        if let presets = manifest.presets {
            if !presets.isEmpty {
                guard manifest.sdkVersion == 2, manifest.requiredCapabilities?.contains("config.presets") == true else {
                    throw PluginFailure.invalidPackage(L10n.tr("预设选项与多变体配置需要声明 config.presets 能力"))
                }
            }
            try validatePresets(presets, manifest: manifest)
        }
        for host in manifest.allowedHosts {
            guard host == host.lowercased(), host.range(of: "^(\\*\\.)?[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$", options: .regularExpression) != nil,
                  !host.contains(".."), !host.hasPrefix("*." ) || host.dropFirst(2).contains(".") else {
                throw PluginFailure.invalidPackage(L10n.tr("网络主机声明无效"))
            }
        }
        if let update = manifest.updateURL { _ = try PluginNetworkPolicy.securePackageURL(update) }
    }

    private static func validateOptions(_ options: [PluginField.Option]) throws {
        guard options.count <= 100 else {
            throw PluginFailure.invalidPackage(L10n.tr("表单字段无效"))
        }
        var seen = Set<String>()
        for option in options {
            guard !option.value.isEmpty, option.value.count <= 200,
                  !option.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  option.label.count <= 100,
                  seen.insert(option.value).inserted else {
                throw PluginFailure.invalidPackage(L10n.tr("表单字段无效"))
            }
        }
    }

    private static func validateEndpointComposer(_ composer: PluginEndpointComposer, manifest: PluginManifest) throws {
        guard manifest.endpointFields.contains(composer.targetField) else {
            throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 必须指向已声明的 endpointFields"))
        }
        let fieldIDs = Set(manifest.fields.map(\.id))
        let parts = composer.parts ?? []
        guard parts.count <= 8 else {
            throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
        }
        var partIDs = Set<String>()
        for part in parts {
            guard part.id.range(of: "^[A-Za-z][A-Za-z0-9_]{0,63}$", options: .regularExpression) != nil,
                  !fieldIDs.contains(part.id), partIDs.insert(part.id).inserted,
                  !part.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, part.label.count <= 100,
                  (part.placeholder?.count ?? 0) <= 1000,
                  (part.help?.count ?? 0) <= 4000,
                  (part.defaultValue?.count ?? 0) <= 200 else {
                throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
            }
            if part.forbidPath == true, part.pattern != .url {
                throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
            }
            if let options = part.options {
                try validateOptions(options)
            }
        }
        switch composer.mode {
        case .appendPath:
            guard composer.template == nil, (composer.templateRules ?? []).isEmpty,
                  parts.count == 2, parts[0].pattern == .url else {
                throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
            }
        case .template:
            guard let template = composer.template,
                  let placeholders = PluginEndpointComposerEngine.placeholderIDs(in: template),
                  !placeholders.isEmpty, placeholders.count <= 4 else {
                throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
            }
            let textFieldIDs = Set(manifest.fields.filter { $0.type == .text && $0.id != composer.targetField }.map(\.id))
            let allowedIDs = textFieldIDs.union(partIDs)
            guard placeholders.allSatisfy({ allowedIDs.contains($0) }),
                  partIDs.allSatisfy({ placeholders.contains($0) }) else {
                throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
            }
            let placeholderSet = Set(placeholders)
            let rules = composer.templateRules ?? []
            guard rules.count <= 16 else {
                throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
            }
            for rule in rules {
                let hasEquals = !(rule.equals ?? "").isEmpty
                let hasPrefix = !(rule.prefix ?? "").isEmpty
                guard placeholderSet.contains(rule.field),
                      hasEquals != hasPrefix,
                      let rulePlaceholders = PluginEndpointComposerEngine.placeholderIDs(in: rule.template),
                      rulePlaceholders.allSatisfy({ placeholderSet.contains($0) }) else {
                    throw PluginFailure.invalidPackage(L10n.tr("endpointComposer 配置无效"))
                }
            }
        }
    }

    private static func validatePresets(_ presets: [PluginPreset], manifest: PluginManifest) throws {
        guard presets.count <= 16 else {
            throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
        }
        let fieldsByID = Dictionary(uniqueKeysWithValues: manifest.fields.map { ($0.id, $0) })
        var seenIDs = Set<String>()
        for preset in presets {
            guard preset.id.range(of: "^[a-z0-9][a-z0-9-]{0,31}$", options: .regularExpression) != nil,
                  seenIDs.insert(preset.id).inserted,
                  !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, preset.name.count <= 100,
                  (preset.subtitle?.count ?? 0) <= 400 else {
                throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
            }
            if let brand = preset.brand {
                guard brand.range(of: "^[a-z0-9-]{1,32}$", options: .regularExpression) != nil else {
                    throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                }
            }
            if let suffixes = preset.matchHostSuffixes {
                guard suffixes.count <= 16, suffixes.allSatisfy({ suffix in
                    suffix == suffix.lowercased() && suffix.hasPrefix(".") && suffix.count <= 128 &&
                    suffix.dropFirst().range(of: "^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$", options: .regularExpression) != nil &&
                    !suffix.contains("..")
                }) else {
                    throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                }
            }
            if let contains = preset.matchHostContains {
                guard contains.count <= 16, contains.allSatisfy({ token in
                    token == token.lowercased() && !token.isEmpty && token.count <= 64 &&
                    token.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil
                }) else {
                    throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                }
            }
            if let overrides = preset.fieldOverrides {
                for (fieldID, override) in overrides {
                    guard let field = fieldsByID[fieldID] else {
                        throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                    }
                    if let label = override.label {
                        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, label.count <= 100 else {
                            throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                        }
                    }
                    guard (override.placeholder?.count ?? 0) <= 1000,
                          (override.help?.count ?? 0) <= 4000,
                          (override.defaultValue?.count ?? 0) <= 200 else {
                        throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                    }
                    if let options = override.options {
                        guard field.type == .text else {
                            throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                        }
                        try validateOptions(options)
                    }
                    if override.hiddenWhenDefault == true {
                        guard field.type != .secret,
                              let expected = override.defaultValue ?? field.defaultValue,
                              !expected.isEmpty else {
                            throw PluginFailure.invalidPackage(L10n.tr("插件变体声明无效"))
                        }
                    }
                }
            }
            if let composer = preset.endpointComposer {
                try validateEndpointComposer(composer, manifest: manifest)
            }
        }
    }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

public enum PluginNetworkPolicy {
    public static func validate(_ prepared: PreparedUpload, plugin: PluginPackage,
                                configuration: [String: String]) throws {
        guard ["POST", "PUT", "PATCH"].contains(prepared.method),
              prepared.headers.count <= 64, prepared.url.utf8.count <= 8192,
              hasNoForbiddenRawURLCharacters(prepared.url),
              let url = URL(string: prepared.url) else { throw PluginFailure.invalidRequest }
        try validate(url: url, plugin: plugin, configuration: configuration)
        try validateHeaders(prepared.headers, url: url)
        if prepared.body.kind == .multipart {
            guard let field = prepared.body.fileField, !field.isEmpty, field.utf8.count <= 128,
                  safeMultipart(field), (prepared.body.fields?.count ?? 0) <= 64 else { throw PluginFailure.invalidRequest }
            for (key, value) in prepared.body.fields ?? [:] {
                guard !key.isEmpty, key.utf8.count <= 128, safeMultipart(key), value.utf8.count <= 65536 else { throw PluginFailure.invalidRequest }
            }
        } else if prepared.body.kind == .jsonBase64 {
            guard let field = prepared.body.fileField, !field.isEmpty, field.utf8.count <= 128,
                  (prepared.body.fields?.count ?? 0) <= 64 else { throw PluginFailure.invalidRequest }
            for (key, value) in prepared.body.fields ?? [:] {
                guard !key.isEmpty, key.utf8.count <= 128, value.utf8.count <= 65536 else { throw PluginFailure.invalidRequest }
            }
        }
        if let preflights = prepared.preflight {
            guard preflights.count <= 16 else { throw PluginFailure.invalidRequest }
            for step in preflights {
                guard step.method == "MKCOL",
                      step.headers.count <= 64, step.url.utf8.count <= 8192,
                      hasNoForbiddenRawURLCharacters(step.url),
                      let stepURL = URL(string: step.url) else { throw PluginFailure.invalidRequest }
                try validate(url: stepURL, plugin: plugin, configuration: configuration)
                try validateHeaders(step.headers, url: stepURL)
            }
        }
        if let result = prepared.resultURL { try validateResultURL(result) }
    }

    public static func validate(_ step: PreparedStepRequest, plugin: PluginPackage,
                                configuration: [String: String]) throws {
        guard ["GET", "POST", "PUT", "PATCH"].contains(step.method),
              step.headers.count <= 64, step.url.utf8.count <= 8192,
              hasNoForbiddenRawURLCharacters(step.url),
              let url = URL(string: step.url) else { throw PluginFailure.invalidRequest }
        try validate(url: url, plugin: plugin, configuration: configuration)
        try validateHeaders(step.headers, url: url)
        if let body = step.body {
            guard body.utf8.count <= 262_144 else { throw PluginFailure.resourceLimit }
        }
    }

    public static func validate(_ prepared: PreparedDelete, plugin: PluginPackage,
                                configuration: [String: String]) throws {
        guard ["DELETE", "POST"].contains(prepared.method),
              prepared.headers.count <= 64, prepared.url.utf8.count <= 8192,
              hasNoForbiddenRawURLCharacters(prepared.url),
              let url = URL(string: prepared.url) else { throw PluginFailure.invalidRequest }
        try validate(url: url, plugin: plugin, configuration: configuration)
        try validateHeaders(prepared.headers, url: url)
        if let body = prepared.body {
            guard body.utf8.count <= 1024 * 1024 else { throw PluginFailure.resourceLimit }
        }
    }

    private static func validateHeaders(_ headers: [String: String], url: URL) throws {
        let blocked = Set(["content-length", "transfer-encoding", "connection", "cookie", "proxy-authorization", "proxy-connection", "upgrade", "trailer", "te"])
        guard Set(headers.keys.map { $0.lowercased() }).count == headers.count else { throw PluginFailure.invalidRequest }
        for (name, value) in headers {
            guard name.range(of: "^[!#$%&'*+.^_`|~0-9A-Za-z-]+$", options: .regularExpression) != nil,
                  !blocked.contains(name.lowercased()), value.utf8.count <= 16384,
                  !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                throw PluginFailure.invalidRequest
            }
            if name.lowercased() == "host" {
                let rawHost = url.host?.lowercased() ?? ""
                let host = (rawHost.contains(":") && !rawHost.hasPrefix("[")) ? "[\(rawHost)]" : rawHost
                let port = url.port
                let defaultPort = url.scheme?.lowercased() == "https" ? 443 : 80
                let authority = host + ((port != nil && port != defaultPort) ? ":\(port!)" : "")
                guard value.lowercased() == authority else { throw PluginFailure.invalidRequest }
            }
        }
    }

    public static func validate(url: URL, plugin: PluginPackage, configuration: [String: String]) throws {
        guard let target = origin(url), url.user == nil, url.password == nil, url.fragment == nil else { throw PluginFailure.networkDenied }
        let endpoints = plugin.manifest.endpointFields.compactMap { configuration[$0] }.compactMap(URL.init(string:))
        let matchingEndpoint = endpoints.contains { endpoint in
            endpoint.user == nil && endpoint.password == nil && origin(endpoint) == target
        }
        // Only an explicitly configured origin can authorize cleartext requests.
        if matchingEndpoint && (target.scheme == "https" || target.scheme == "http") { return }
        guard target.scheme == "https", target.port == 443, plugin.manifest.allowedHosts.contains(where: { rule in
            if rule.hasPrefix("*.") { return target.host.hasSuffix(String(rule.dropFirst())) && target.host != String(rule.dropFirst(2)) }
            return target.host == rule
        }) else { throw PluginFailure.networkDenied }
    }

    public static func validateResultURL(_ value: String) throws {
        guard value.utf8.count <= 8192, hasNoForbiddenRawURLCharacters(value),
              let url = URL(string: value), let origin = origin(url),
              ["https", "http"].contains(origin.scheme), url.user == nil, url.password == nil else { throw PluginFailure.invalidRequest }
    }

    public static func securePackageURL(_ value: String) throws -> URL {
        guard value.utf8.count <= 8192, hasNoForbiddenRawURLCharacters(value),
              let url = URL(string: value), let origin = origin(url), origin.scheme == "https",
              url.user == nil, url.password == nil, url.fragment == nil else { throw PluginFailure.networkDenied }
        return url
    }
    /// Stricter download target check applied before opening a package/update download
    /// and on every redirect hop: enforces `securePackageURL` and blocks localhost,
    /// loopback, link-local, private, and reserved network hosts.
    public static func secureDownloadURL(_ value: String) throws -> URL {
        let url = try securePackageURL(value)
        guard !isPrivateOrLoopbackHost(url) else { throw PluginFailure.networkDenied }
        return url
    }
    static func isPrivateOrLoopbackHost(_ url: URL) -> Bool {
        guard var host = url.host?.lowercased(), !host.isEmpty else { return true }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") ||
           host == "local" || host.hasSuffix(".local") ||
           host == "localdomain" || host.hasSuffix(".localdomain") ||
           host == "home.arpa" || host.hasSuffix(".home.arpa") {
            return true
        }
        if let ipv4 = parseIPv4(host) {
            return isPrivateOrLoopbackIPv4(ipv4)
        }
        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            return isPrivateOrLoopbackIPv6(bytes)
        }
        return false
    }
    private static func parseIPv4(_ host: String) -> UInt32? {
        var addr = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 {
            return UInt32(bigEndian: addr.s_addr)
        }
        if host.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "." || $0 == "x" || $0 == "X") }),
           host.withCString({ inet_aton($0, &addr) }) != 0 {
            return UInt32(bigEndian: addr.s_addr)
        }
        return nil
    }
    private static func isPrivateOrLoopbackIPv4(_ ip: UInt32) -> Bool {
        let first = (ip >> 24) & 0xFF
        let second = (ip >> 16) & 0xFF
        let third = (ip >> 8) & 0xFF
        if first == 0 { return true }                            // 0.0.0.0/8 unspecified
        if first == 10 { return true }                           // 10.0.0.0/8 private
        if first == 100 && (second & 0xC0) == 64 { return true } // 100.64.0.0/10 CGNAT
        if first == 127 { return true }                          // 127.0.0.0/8 loopback
        if first == 169 && second == 254 { return true }         // 169.254.0.0/16 link-local
        if first == 172 && (16...31).contains(second) { return true } // 172.16.0.0/12 private
        if first == 192 && second == 0 && third == 0 { return true }  // 192.0.0.0/24 IETF protocol
        if first == 192 && second == 168 { return true }         // 192.168.0.0/16 private
        if first == 198 && (second == 18 || second == 19) { return true } // 198.18.0.0/15 benchmark
        if first >= 224 { return true }                          // 224.0.0.0/4 multicast + reserved
        return false
    }
    private static func isPrivateOrLoopbackIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        let first10Zero = bytes[0..<10].allSatisfy { $0 == 0 }
        if first10Zero && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let ipv4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPrivateOrLoopbackIPv4(ipv4)
        }
        if first10Zero && bytes[10] == 0 && bytes[11] == 0 {
            // Covers :: (unspecified), ::1 (loopback), and deprecated IPv4-compatible ::/96.
            return true
        }
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B &&
           bytes[4..<12].allSatisfy({ $0 == 0 }) {
            let ipv4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPrivateOrLoopbackIPv4(ipv4)
        }
        if (bytes[0] & 0xFE) == 0xFC { return true }                       // fc00::/7 ULA
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }   // fe80::/10 link-local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return true }   // fec0::/10 deprecated site-local
        if bytes[0] == 0xFF { return true }                                // ff00::/8 multicast
        return false
    }
    static func hasNoForbiddenRawURLCharacters(_ value: String) -> Bool {
        // Foundation's `URL(string:)` on modern Apple OSes percent-encodes raw
        // backslashes, spaces, and control characters before returning a URL.
        // Reject them on the raw string first so malformed paths cannot slip past `origin(_:)`.
        !value.contains("\\") && !value.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 })
    }
    private struct Origin: Equatable { let scheme: String; let host: String; let port: Int }
    private static func origin(_ url: URL) -> Origin? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
              !url.absoluteString.contains("\\"),
              !url.absoluteString.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 }) else { return nil }
        let port: Int
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let range = components.rangeOfPort, let representation = components.string {
            // URL.port returns nil for an overflowing explicit decimal port.
            // Never reinterpret that malformed authority as the default port.
            guard let explicit = Int(representation[range]) else { return nil }
            port = explicit
        } else { port = url.port ?? (scheme == "https" ? 443 : 80) }
        guard (1...65535).contains(port) else { return nil }
        return Origin(scheme: scheme, host: host, port: port)
    }
    private static func safeMultipart(_ value: String) -> Bool {
        !value.contains("\"") && !value.contains("\\") && !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
    }
}
