import UPicLocalization
import Foundation
import CryptoKit
import UniformTypeIdentifiers
import UPicDomain

public enum LegacyImportError: Error, LocalizedError, Sendable {
    case invalidFormat
    case tooLarge
    public var errorDescription: String? {
        switch self {
        case .invalidFormat: L10n.tr("请选择旧版存储服务列表的 JSON，或包含 hosts 和 history 数组的 JSON 导出。")
        case .tooLarge: L10n.tr("导出文件过大，请拆分后导入。")
        }
    }
}

/// Numeric database exports use different epochs. A caller must explicitly identify
/// the source before interpreting numeric dates; ISO 8601 needs no such assumption.
public enum LegacyNumericDateEpoch: Sendable { case unix, appleReference }

/// Preview is deliberately not Codable: extracted secrets must never become an export/log.
/// Configurations use an allowlist; unsupported providers and ambiguous endpoints need review.
public struct LegacyImportPreview: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let destinations: [Destination]
    public let records: [UploadRecord]
    public let warnings: [String]
    public let credentialCount: Int
    public var description: String {
        "LegacyImportPreview(destinations: \(destinations.count), records: \(records.count), credentialCount: \(credentialCount), warnings: \(warnings.count))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["summary": description]) }
}

public struct LegacyImportReport: Equatable, Sendable {
    public let destinations: Int
    public let records: Int
    public let skippedExisting: Int
}

public enum LegacyMigration {
    /// Reads provided bytes only. This never locates, opens, modifies, or upgrades an old database.
    /// Supported host shapes are macOS Host.serialize and iOS HostDbModel/HostModel JSON.
    /// History rows follow the verified WCDB HistoryModel/HistoryThumbnailModel field names.
    public static func preview(json data: Data, numericDateEpoch: LegacyNumericDateEpoch? = nil) throws -> LegacyImportPreview {
        guard data.count <= 32 * 1024 * 1024 else { throw LegacyImportError.tooLarge }
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw LegacyImportError.invalidFormat }
        let hosts: [Any], history: [Any]
        if let list = root as? [Any] { hosts = list; history = [] }
        else if let object = root as? [String: Any], object["hosts"] != nil || object["history"] != nil {
            guard object["hosts"] == nil || object["hosts"] is [Any],
                  object["history"] == nil || object["history"] is [Any] else { throw LegacyImportError.invalidFormat }
            hosts = object["hosts"] as? [Any] ?? []; history = object["history"] as? [Any] ?? []
        } else if let object = root as? [String: Any], object["type"] != nil, object["id"] != nil {
            hosts = [object]; history = []
        } else { throw LegacyImportError.invalidFormat }
        return try preview(hosts: hosts, history: history, numericDateEpoch: numericDateEpoch)
    }

    static func preview(hosts: [Any], history: [Any], numericDateEpoch: LegacyNumericDateEpoch? = nil) throws -> LegacyImportPreview {
        guard hosts.count + history.count <= 50_000 else { throw LegacyImportError.tooLarge }

        var destinations: [Destination] = [], records: [UploadRecord] = [], warnings: [String] = []
        var credentialCount = 0
        var byLegacyID: [String: Destination] = [:]
        for (index, row) in hosts.enumerated() {
            guard let host = dictionary(row), let id = string(host["id"]), !id.isEmpty,
                  let type = hostType(host["type"]), let plugin = pluginIDs[type] else {
                warnings.append(L10n.tr("第 \(index + 1) 个存储服务的格式或类型暂不支持自动转换。"))
                continue
            }
            guard byLegacyID[id] == nil else { warnings.append(L10n.tr("第 \(index + 1) 个存储服务标识重复，已跳过。")); continue }
            guard let old = dictionary(host["data"]) else {
                warnings.append(L10n.tr("第 \(index + 1) 个存储服务缺少可读取的配置，已跳过。"))
                continue
            }
            var config: [String: String] = [:], secrets: [String: String] = [:]
            if type == "imgur" {
                config["authMode"] = "clientID"
                secrets["clientID"] = string(old["clientId"])
            } else if type == "github" {
                for key in ["owner", "repo", "branch"] { config[key] = string(old[key]) }
                secrets["token"] = string(old["token"])
                if let domain = string(old["domain"]), validWebURL(domain) { config["customBaseURL"] = domain }
            } else {
                if let domain = string(old["domain"]), validWebURL(domain) { config["publicBaseURL"] = domain }
                config["bucket"] = string(old["bucket"])
                if let region = string(old["region"])?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    config["region"] = type == "aliyun_oss" && region.lowercased().hasPrefix("oss-")
                        ? String(region.dropFirst(4)) : region
                }
                if type == "s3", let rawACL = string(old["acl"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                   s3CannedACLs.contains(rawACL) {
                    config["acl"] = rawACL
                }
                secrets["accessKey"] = string(old[type == "tencent_cos" ? "secretId" : "accessKey"])
                secrets["secretKey"] = string(old["secretKey"])
                // Old S3 endpoints may be service-level rather than bucket-level, and provider
                // region enums are not a verified complete endpoint mapping. Never guess a destination.
                warnings.append(L10n.tr("第 \(index + 1) 个存储服务需要核对上传地址、区域和公开访问地址后才能上传。"))
            }
            secrets = secrets.filter { !$0.value.isEmpty }
            if !secrets.isEmpty { credentialCount += 1 }
            config.merge(secrets) { _, secret in secret }
            let hasUnconvertedACL = !(string(old["acl"]) ?? "").isEmpty && config["acl"] == nil
            if !(string(old["saveKeyPath"]) ?? "").isEmpty || hasUnconvertedACL {
                warnings.append(L10n.tr("第 \(index + 1) 个存储服务的旧保存路径或 ACL 未自动转换。"))
            }
            let rawName = string(host["name"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty == false ? rawName! : L10n.tr("导入的存储服务"))
            let destination = Destination(id: stableID("host:\(type):\(id)"),
                                          name: name,
                                          pluginID: plugin, configuration: config,
                                          urlSuffix: string(old["suffix"]) ?? "")
            destinations.append(destination); byLegacyID[id] = destination
        }
        var recordIDs = Set<UUID>()
        for (index, row) in history.enumerated() {
            guard let item = dictionary(row), let url = item["url"] as? String, validWebURL(url),
                  let date = date(item["createdDate"], numericEpoch: numericDateEpoch) else {
                warnings.append(L10n.tr("第 \(index + 1) 条历史缺少有效链接或明确日期，已跳过。"))
                continue
            }
            let destination = string(item["host"]).flatMap { byLegacyID[$0] }
            let identifier = string(item["identifier"]) ?? ""
            let id = stableID("history:\(identifier):\(url):\(date.timeIntervalSince1970)")
            guard recordIDs.insert(id).inserted else { continue }
            let name = string(item["originalFilename"]) ?? URL(string: url)?.lastPathComponent ?? "file"
            let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let record = UploadRecord(id: id, destinationID: destination?.id ?? stableID("legacy-unassigned"),
                destinationName: destination?.name ?? L10n.tr("旧版历史"), pluginID: destination?.pluginID ?? "legacy.unknown",
                filename: name.isEmpty ? "file" : name, mimeType: mime,
                byteCount: max(0, (item["size"] as? NSNumber)?.int64Value ?? 0), url: url, createdAt: date)
            records.append(record)
        }
        if !history.isEmpty { warnings.append(L10n.tr("历史仅导入链接和文件信息；原始文件与旧缩略图不会导入。")) }
        return LegacyImportPreview(destinations: destinations, records: records, warnings: warnings, credentialCount: credentialCount)
    }

    static let pluginIDs = ["s3": "app.upic.s3", "aliyun_oss": "app.upic.oss",
                            "tencent_cos": "app.upic.cos", "qiniu_kodo": "app.upic.qiniu", "imgur": "app.upic.imgur",
                            "github": "app.upic.github"]

    private static let s3CannedACLs: Set<String> = [
        "private", "public-read", "public-read-write", "authenticated-read",
        "aws-exec-read", "bucket-owner-read", "bucket-owner-full-control"
    ]

    /// Legacy macOS 1.x persisted `HostType` as an integer in early releases before switching to string raw values.
    private static let legacyIntegerHostTypes: [Int: String] = [
        -1: "custom", 1: "smms", 2: "qiniu_kodo", 3: "upyun_uss", 4: "aliyun_oss", 5: "tencent_cos",
        6: "github", 7: "gitee", 8: "weibo", 9: "s3", 10: "imgur", 11: "baidu_bos"
    ]

    static func hostType(_ value: Any?) -> String? {
        if let string = value as? String, !string.isEmpty { return string }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let doubleValue = number.doubleValue
            if doubleValue.isFinite, floor(doubleValue) == doubleValue {
                return legacyIntegerHostTypes[number.intValue]
            }
        }
        return nil
    }

    static func isSupportedHostType(_ type: String) -> Bool {
        pluginIDs[type] != nil
    }

    /// Both iOS 1.4.5 and macOS 1.4.9 automatically seed an empty default SMMS entry on first launch.
    static func isUntouchedDefaultSMMS(_ host: [String: Any]) -> Bool {
        guard hostType(host["type"]) == "smms" else { return false }
        guard let config = dictionary(host["data"]) else { return true }
        return config.values.allSatisfy { value in
            if value is NSNull { return true }
            if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return false
        }
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        if let dictionary = value as? [String: Any] { return dictionary }
        guard let text = value as? String, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    static func validWebURL(_ text: String, httpsOnly: Bool = false) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              (httpsOnly ? ["https"] : ["http", "https"]).contains(scheme),
              url.host != nil, url.user == nil, url.password == nil else { return false }
        return true
    }

    static func date(_ value: Any?, numericEpoch: LegacyNumericDateEpoch?) -> Date? {
        if let value = value as? String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        }
        guard let value = value as? NSNumber, let numericEpoch, value.doubleValue.isFinite else { return nil }
        switch numericEpoch {
        case .unix: return Date(timeIntervalSince1970: value.doubleValue)
        case .appleReference: return Date(timeIntervalSinceReferenceDate: value.doubleValue)
        }
    }

    private static func stableID(_ value: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("uPic.Next.Legacy:\(value)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80; bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension LibraryStore {
    /// Apply only a reviewed preview. Existing IDs, including tombstones, are preserved.
    public func importLegacy(_ preview: LegacyImportPreview, expectedGeneration: UUID) throws -> LegacyImportReport {
        try importValues(destinations: preview.destinations, records: preview.records,
                         expectedGeneration: expectedGeneration)
    }
}
