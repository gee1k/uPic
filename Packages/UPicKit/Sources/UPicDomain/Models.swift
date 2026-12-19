import UPicLocalization
import Foundation

public struct Destination: Codable, Identifiable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var id: UUID
    public var name: String
    public var pluginID: String
    public var pluginSourceURL: String?
    /// Version whose form produced this configuration; a recovery hint, not a
    /// per-job execution pin. Old snapshots decode this optional field as nil.
    public var configuredPluginVersion: String?
    /// The complete provider configuration, including secret fields. It is
    /// persisted and synchronized as one destination; the pinned plugin's
    /// manifest separates public fields from secrets only at execution time.
    public var configuration: [String: String]
    public var imageOptions: ImageOptions
    public var fileSaveOptions: FileSaveOptions
    public var urlSuffix: String
    public var createdAt: Date
    public var updatedAt: Date
    public var revision: UUID
    public var deletedAt: Date?

    /// A destination contains secrets. Debug interpolation must never become a credential export.
    public var description: String { "Destination(id: \(id), plugin: \(pluginID), configurationFields: \(configuration.count))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["summary": description]) }

    public init(id: UUID = UUID(), name: String, pluginID: String,
                configuration: [String: String] = [:],
                imageOptions: ImageOptions = .init(), createdAt: Date = .now,
                updatedAt: Date = .now, revision: UUID = UUID(), deletedAt: Date? = nil, pluginSourceURL: String? = nil,
                configuredPluginVersion: String? = nil, fileSaveOptions: FileSaveOptions = .init(),
                urlSuffix: String = "") {
        self.id = id; self.name = name; self.pluginID = pluginID
        self.configuration = configuration
        self.pluginSourceURL = pluginSourceURL
        self.configuredPluginVersion = configuredPluginVersion
        self.imageOptions = imageOptions; self.createdAt = createdAt
        self.fileSaveOptions = fileSaveOptions
        self.urlSuffix = urlSuffix
        self.updatedAt = updatedAt; self.revision = revision; self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, pluginID, pluginSourceURL, configuredPluginVersion, configuration, imageOptions, fileSaveOptions, urlSuffix
        case createdAt, updatedAt, revision, deletedAt
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id); name = try values.decode(String.self, forKey: .name)
        pluginID = try values.decode(String.self, forKey: .pluginID)
        pluginSourceURL = try values.decodeIfPresent(String.self, forKey: .pluginSourceURL)
        configuredPluginVersion = try values.decodeIfPresent(String.self, forKey: .configuredPluginVersion)
        configuration = try values.decode([String: String].self, forKey: .configuration)
        imageOptions = try values.decode(ImageOptions.self, forKey: .imageOptions)
        fileSaveOptions = try values.decodeIfPresent(FileSaveOptions.self, forKey: .fileSaveOptions) ?? .init()
        urlSuffix = try values.decodeIfPresent(String.self, forKey: .urlSuffix) ?? ""
        createdAt = try values.decode(Date.self, forKey: .createdAt); updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        revision = try values.decode(UUID.self, forKey: .revision); deletedAt = try values.decodeIfPresent(Date.self, forKey: .deletedAt)
    }
}

public enum ImageOutputFormat: String, Codable, CaseIterable, Sendable {
    case original, jpeg, webp, avif, png

    public var label: String {
        switch self {
        case .original: L10n.tr("原格式")
        case .jpeg: "JPEG"
        case .webp: "WebP"
        case .avif: "AVIF"
        case .png: "PNG"
        }
    }
}

public struct ImageOptions: Codable, Equatable, Sendable {
    public var maximumDimension: Int?
    public var jpegQuality: Double?
    public var convertHEICToJPEG: Bool
    public var outputFormat: ImageOutputFormat
    public var removeLocation: Bool

    public var isActive: Bool {
        maximumDimension != nil || jpegQuality != nil || convertHEICToJPEG || outputFormat != .original || removeLocation
    }

    public init(maximumDimension: Int? = nil, jpegQuality: Double? = nil,
                convertHEICToJPEG: Bool = false, removeLocation: Bool = false,
                outputFormat: ImageOutputFormat = .original) {
        self.maximumDimension = maximumDimension; self.jpegQuality = jpegQuality
        self.convertHEICToJPEG = convertHEICToJPEG; self.removeLocation = removeLocation
        self.outputFormat = outputFormat
    }

    private enum CodingKeys: String, CodingKey {
        case maximumDimension, jpegQuality, convertHEICToJPEG, outputFormat, removeLocation
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        maximumDimension = try values.decodeIfPresent(Int.self, forKey: .maximumDimension)
        jpegQuality = try values.decodeIfPresent(Double.self, forKey: .jpegQuality)
        convertHEICToJPEG = try values.decodeIfPresent(Bool.self, forKey: .convertHEICToJPEG) ?? false
        removeLocation = try values.decodeIfPresent(Bool.self, forKey: .removeLocation) ?? false
        outputFormat = try values.decodeIfPresent(ImageOutputFormat.self, forKey: .outputFormat) ?? .original
    }
}

public struct OutputTemplatePreset: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var template: String

    public init(id: UUID = UUID(), name: String, template: String) {
        self.id = id
        self.name = name
        self.template = template
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.name.utf8.elementsEqual(rhs.name.utf8)
            && lhs.template.utf8.elementsEqual(rhs.template.utf8)
    }
}

public enum OutputFormat: String, Codable, CaseIterable, Sendable {
    case url, markdown, html, custom
    public static func isValidCustomTemplate(_ template: String) -> Bool {
        !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    public var label: String {
        switch self { case .url: "URL"; case .markdown: "Markdown"; case .html: "HTML"; case .custom: L10n.tr("自定义") }
    }
    public static func formatURL(_ url: String, encodeURLPath: Bool = false, urlSuffix: String = "") -> String {
        var result = encodeURLPath ? encodePathSegments(in: url) : url
        result = appendURLSuffix(urlSuffix, to: result)
        return result
    }
    public func render(url: String, filename: String, template: String = "{url}",
                       encodeURLPath: Bool = false, urlSuffix: String = "") -> String {
        let formattedURL = Self.formatURL(url, encodeURLPath: encodeURLPath, urlSuffix: urlSuffix)
        switch self {
        case .url: return formattedURL
        case .markdown:
            let alt = filename.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            let target = formattedURL.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            return "![\(alt)](<\(target)>)"
        case .html:
            func escaped(_ value: String) -> String {
                value.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "\"", with: "&quot;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            }
            return "<img src=\"\(escaped(formattedURL))\" alt=\"\(escaped(filename))\" />"
        case .custom:
            // Older saved settings can contain an empty template. Never turn a
            // usable link into an empty clipboard result, and preserve valid
            // templates exactly, including their intentional whitespace.
            guard Self.isValidCustomTemplate(template) else { return formattedURL }
            // Replace tokens in one pass: filenames cannot inject a second template expansion.
            let rendered = template.components(separatedBy: "{url}").map {
                $0.replacingOccurrences(of: "{filename}", with: filename)
            }.joined(separator: formattedURL)
            return Self.isValidCustomTemplate(rendered) ? rendered : formattedURL
        }
    }

    private static func encodePathSegments(in url: String) -> String {
        guard let schemeEnd = url.range(of: "://")?.upperBound else { return url }
        let afterScheme = url[schemeEnd...]
        guard let pathStart = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }),
              afterScheme[pathStart] == "/" else { return url }
        let tailStart = afterScheme[pathStart...].firstIndex(where: { $0 == "?" || $0 == "#" }) ?? url.endIndex
        let prefix = url[..<pathStart]
        let path = url[pathStart..<tailStart]
        let tail = url[tailStart...]
        let encodedPath = path.split(separator: "/", omittingEmptySubsequences: false)
            .map { encodePathSegment(String($0)) }
            .joined(separator: "/")
        return String(prefix) + encodedPath + String(tail)
    }

    private static func encodePathSegment(_ segment: String) -> String {
        let bytes = Array(segment.utf8)
        var result = ""
        result.reserveCapacity(bytes.count)
        var index = 0
        let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)
        func isHex(_ b: UInt8) -> Bool {
            (48...57).contains(b) || (65...70).contains(b) || (97...102).contains(b)
        }
        func isSafe(_ b: UInt8) -> Bool {
            (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) ||
            b == 45 || b == 46 || b == 95 || b == 126 || // - . _ ~
            b == 33 || b == 36 || b == 38 || b == 42 || b == 43 || b == 44 || b == 58 || b == 59 || b == 61 || b == 64 // ! $ & * + , : ; = @
        }
        while index < bytes.count {
            let b = bytes[index]
            if b == 37, index + 2 < bytes.count, isHex(bytes[index + 1]), isHex(bytes[index + 2]) {
                result.append("%")
                result.append(Character(UnicodeScalar(bytes[index + 1])))
                result.append(Character(UnicodeScalar(bytes[index + 2])))
                index += 3
            } else if isSafe(b) {
                result.append(Character(UnicodeScalar(b)))
                index += 1
            } else {
                result.append("%")
                result.append(Character(UnicodeScalar(hexDigits[Int(b >> 4)])))
                result.append(Character(UnicodeScalar(hexDigits[Int(b & 0x0F)])))
                index += 1
            }
        }
        return result
    }

    private static func appendURLSuffix(_ rawSuffix: String, to url: String) -> String {
        let suffix = rawSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !suffix.isEmpty, !url.isEmpty else { return url }
        let fragmentIndex = url.firstIndex(of: "#")
        let beforeFragment = fragmentIndex.map { String(url[..<$0]) } ?? url
        let fragment = fragmentIndex.map { String(url[$0...]) } ?? ""
        if suffix.hasPrefix("?") {
            let body = suffix.dropFirst()
            guard !body.isEmpty else { return url }
            return beforeFragment + (beforeFragment.contains("?") ? "&" : "?") + body + fragment
        } else if suffix.hasPrefix("&") {
            let body = suffix.dropFirst()
            guard !body.isEmpty else { return url }
            return beforeFragment + (beforeFragment.contains("?") ? "&" : "?") + body + fragment
        } else {
            if let queryIndex = beforeFragment.firstIndex(of: "?") {
                return String(beforeFragment[..<queryIndex]) + suffix + String(beforeFragment[queryIndex...]) + fragment
            }
            return beforeFragment + suffix + fragment
        }
    }
}

public struct AppPreferences: Codable, Equatable, Sendable {
    public var defaultDestinationID: UUID?
    public var outputFormat: OutputFormat
    public var outputTemplate: String
    public var encodeURLPath: Bool
    public var customOutputTemplates: [OutputTemplatePreset]
    public var copyAfterUpload: Bool
    public var thumbnailBudgetBytes: Int64
    public var updatedAt: Date
    public init(defaultDestinationID: UUID? = nil, outputFormat: OutputFormat = .url,
                outputTemplate: String = "{url}", copyAfterUpload: Bool = true,
                thumbnailBudgetBytes: Int64 = 100 * 1024 * 1024, updatedAt: Date = .now,
                encodeURLPath: Bool = false, customOutputTemplates: [OutputTemplatePreset] = []) {
        self.defaultDestinationID = defaultDestinationID; self.outputFormat = outputFormat
        self.outputTemplate = outputTemplate; self.copyAfterUpload = copyAfterUpload
        self.thumbnailBudgetBytes = thumbnailBudgetBytes; self.updatedAt = updatedAt
        self.encodeURLPath = encodeURLPath
        self.customOutputTemplates = customOutputTemplates
    }

    private enum CodingKeys: String, CodingKey {
        case defaultDestinationID, outputFormat, outputTemplate, encodeURLPath, customOutputTemplates
        case copyAfterUpload, thumbnailBudgetBytes, updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        defaultDestinationID = try values.decodeIfPresent(UUID.self, forKey: .defaultDestinationID)
        outputFormat = try values.decodeIfPresent(OutputFormat.self, forKey: .outputFormat) ?? .url
        outputTemplate = try values.decodeIfPresent(String.self, forKey: .outputTemplate) ?? "{url}"
        encodeURLPath = try values.decodeIfPresent(Bool.self, forKey: .encodeURLPath) ?? false
        customOutputTemplates = try values.decodeIfPresent([OutputTemplatePreset].self, forKey: .customOutputTemplates) ?? []
        copyAfterUpload = try values.decodeIfPresent(Bool.self, forKey: .copyAfterUpload) ?? true
        thumbnailBudgetBytes = try values.decodeIfPresent(Int64.self, forKey: .thumbnailBudgetBytes) ?? 100 * 1024 * 1024
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.defaultDestinationID == rhs.defaultDestinationID && lhs.outputFormat == rhs.outputFormat
            // Templates are literal output data, not display names. Swift's
            // canonical Unicode equality would discard byte-changing edits.
            && lhs.outputTemplate.utf8.elementsEqual(rhs.outputTemplate.utf8)
            && lhs.encodeURLPath == rhs.encodeURLPath
            && lhs.customOutputTemplates == rhs.customOutputTemplates
            && lhs.copyAfterUpload == rhs.copyAfterUpload
            && lhs.thumbnailBudgetBytes == rhs.thumbnailBudgetBytes && lhs.updatedAt == rhs.updatedAt
    }
}

/// A user edit carries only the fields it changes, never a stale full snapshot.
public enum PreferenceChange: Equatable, Sendable {
    case defaultDestinationID(UUID?)
    case defaultDestinationIfUnset(UUID)
    case outputFormat(OutputFormat)
    case outputTemplate(String)
    case encodeURLPath(Bool)
    case customOutputTemplates([OutputTemplatePreset])
    case copyAfterUpload(Bool)
    case thumbnailBudgetBytes(Int64)

    public static func changes(from oldValue: AppPreferences, to value: AppPreferences) -> [Self] {
        var changes: [Self] = []
        if oldValue.defaultDestinationID != value.defaultDestinationID { changes.append(.defaultDestinationID(value.defaultDestinationID)) }
        if oldValue.outputFormat != value.outputFormat { changes.append(.outputFormat(value.outputFormat)) }
        if !oldValue.outputTemplate.utf8.elementsEqual(value.outputTemplate.utf8) { changes.append(.outputTemplate(value.outputTemplate)) }
        if oldValue.encodeURLPath != value.encodeURLPath { changes.append(.encodeURLPath(value.encodeURLPath)) }
        if oldValue.customOutputTemplates != value.customOutputTemplates { changes.append(.customOutputTemplates(value.customOutputTemplates)) }
        if oldValue.copyAfterUpload != value.copyAfterUpload { changes.append(.copyAfterUpload(value.copyAfterUpload)) }
        if oldValue.thumbnailBudgetBytes != value.thumbnailBudgetBytes { changes.append(.thumbnailBudgetBytes(value.thumbnailBudgetBytes)) }
        return changes
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.defaultDestinationID(a), .defaultDestinationID(b)): a == b
        case let (.defaultDestinationIfUnset(a), .defaultDestinationIfUnset(b)): a == b
        case let (.outputFormat(a), .outputFormat(b)): a == b
        case let (.outputTemplate(a), .outputTemplate(b)): a.utf8.elementsEqual(b.utf8)
        case let (.encodeURLPath(a), .encodeURLPath(b)): a == b
        case let (.customOutputTemplates(a), .customOutputTemplates(b)): a == b
        case let (.copyAfterUpload(a), .copyAfterUpload(b)): a == b
        case let (.thumbnailBudgetBytes(a), .thumbnailBudgetBytes(b)): a == b
        default: false
        }
    }
}

public struct UploadRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var destinationID: UUID
    public var destinationName: String
    public var pluginID: String
    public var filename: String
    public var mimeType: String
    public var byteCount: Int64
    public var originalByteCount: Int64?
    public var uploadedByteCount: Int64?
    public var url: String
    public var remoteID: String?
    public var remoteKey: String?
    public var thumbnailName: String?
    public var thumbnailPurgedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), destinationID: UUID, destinationName: String, pluginID: String,
                filename: String, mimeType: String, byteCount: Int64, url: String,
                remoteID: String? = nil, thumbnailName: String? = nil,
                thumbnailPurgedAt: Date? = nil, createdAt: Date = .now,
                updatedAt: Date = .now, deletedAt: Date? = nil,
                originalByteCount: Int64? = nil, uploadedByteCount: Int64? = nil,
                remoteKey: String? = nil) {
        self.id = id; self.destinationID = destinationID; self.destinationName = destinationName
        self.pluginID = pluginID; self.filename = filename; self.mimeType = mimeType
        self.byteCount = byteCount; self.originalByteCount = originalByteCount
        self.uploadedByteCount = uploadedByteCount
        self.url = url; self.remoteID = remoteID; self.remoteKey = remoteKey
        self.thumbnailName = thumbnailName; self.thumbnailPurgedAt = thumbnailPurgedAt
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.deletedAt = deletedAt
    }
}

public enum UploadState: String, Codable, Sendable, CaseIterable {
    case queued, preparing, uploading, finishing, succeeded, failed, cancelled, uncertain
    public var isTerminal: Bool { [.succeeded, .failed, .cancelled, .uncertain].contains(self) }
    public var label: String {
        switch self {
        case .queued: L10n.tr("等待上传"); case .preparing: L10n.tr("准备中"); case .uploading: L10n.tr("上传中")
        case .finishing: L10n.tr("处理结果"); case .succeeded: L10n.tr("已完成"); case .failed: L10n.tr("上传失败")
        case .cancelled: L10n.tr("已取消"); case .uncertain: L10n.tr("结果待确认")
        }
    }
}

public struct UploadJob: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var batchID: UUID
    public var position: Int
    public var destination: Destination
    public var pluginVersion: String
    public var filename: String
    /// Frozen transmitted name, including the processed file's actual extension.
    /// Older jobs preserve their original wire name by falling back to filename.
    public var uploadFilename: String?
    public var effectiveUploadFilename: String { uploadFilename ?? filename }
    public var stagedFileName: String
    public var objectKey: String
    public var state: UploadState
    public var progress: Double
    public var errorMessage: String?
    public var resultURL: String?
    public var originalByteCount: Int64?
    public var uploadedByteCount: Int64?
    public var createdAt: Date
    public var updatedAt: Date
    public var transferSessionID: String?
    /// Local retry identity. Older persisted jobs without this field use their
    /// job ID until an explicit retry assigns a new attempt.
    public var attemptID: UUID?
    /// SHA-256 hex digest computed during staging so execution avoids re-hashing
    /// the staged file when its byte length is unchanged.
    public var stagedSHA256: String?
    /// MD5 hex digest computed during staging alongside `stagedSHA256`.
    public var stagedMD5: String?
    /// Tracks whether a Keychain upload checkpoint may exist for this job so
    /// fresh `.queued` jobs skip an unnecessary Keychain lookup.
    public var hasCheckpoint: Bool?
    /// Persisted so other processes observing an automation upload leave the clipboard alone.
    public var suppressAutoCopy: Bool?
    public var executionAttemptID: UUID { attemptID ?? id }
    public init(id: UUID = UUID(), batchID: UUID = UUID(), position: Int = 0,
                destination: Destination, pluginVersion: String, filename: String,
                stagedFileName: String, objectKey: String, state: UploadState = .queued,
                progress: Double = 0, errorMessage: String? = nil, resultURL: String? = nil,
                createdAt: Date = .now, updatedAt: Date = .now, transferSessionID: String? = nil,
                attemptID: UUID? = nil, uploadFilename: String? = nil,
                originalByteCount: Int64? = nil, uploadedByteCount: Int64? = nil,
                stagedSHA256: String? = nil, stagedMD5: String? = nil,
                hasCheckpoint: Bool? = nil, suppressAutoCopy: Bool? = nil) {
        self.id = id; self.batchID = batchID; self.position = position; self.destination = destination
        self.pluginVersion = pluginVersion; self.filename = filename; self.stagedFileName = stagedFileName
        self.uploadFilename = uploadFilename
        self.objectKey = objectKey; self.state = state; self.progress = progress
        self.errorMessage = errorMessage; self.resultURL = resultURL
        self.originalByteCount = originalByteCount; self.uploadedByteCount = uploadedByteCount
        self.createdAt = createdAt; self.updatedAt = updatedAt
        self.transferSessionID = transferSessionID
        self.attemptID = attemptID
        self.stagedSHA256 = stagedSHA256
        self.stagedMD5 = stagedMD5
        self.hasCheckpoint = hasCheckpoint
        self.suppressAutoCopy = suppressAutoCopy
    }
}

public struct LibrarySnapshot: Codable, Equatable, Sendable {
    public var destinations: [Destination]
    public var records: [UploadRecord]
    public var jobs: [UploadJob]
    public var preferences: AppPreferences
    public init(destinations: [Destination] = [], records: [UploadRecord] = [],
                jobs: [UploadJob] = [], preferences: AppPreferences = .init()) {
        self.destinations = destinations; self.records = records; self.jobs = jobs; self.preferences = preferences
    }
}
