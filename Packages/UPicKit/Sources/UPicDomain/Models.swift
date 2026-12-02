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
                configuredPluginVersion: String? = nil, fileSaveOptions: FileSaveOptions = .init()) {
        self.id = id; self.name = name; self.pluginID = pluginID
        self.configuration = configuration
        self.pluginSourceURL = pluginSourceURL
        self.configuredPluginVersion = configuredPluginVersion
        self.imageOptions = imageOptions; self.createdAt = createdAt
        self.fileSaveOptions = fileSaveOptions
        self.updatedAt = updatedAt; self.revision = revision; self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, pluginID, pluginSourceURL, configuredPluginVersion, configuration, imageOptions, fileSaveOptions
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
        createdAt = try values.decode(Date.self, forKey: .createdAt); updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        revision = try values.decode(UUID.self, forKey: .revision); deletedAt = try values.decodeIfPresent(Date.self, forKey: .deletedAt)
    }
}

public struct ImageOptions: Codable, Equatable, Sendable {
    public var maximumDimension: Int?
    public var jpegQuality: Double?
    public var convertHEICToJPEG: Bool
    public var removeLocation: Bool
    public init(maximumDimension: Int? = nil, jpegQuality: Double? = nil,
                convertHEICToJPEG: Bool = false, removeLocation: Bool = false) {
        self.maximumDimension = maximumDimension; self.jpegQuality = jpegQuality
        self.convertHEICToJPEG = convertHEICToJPEG; self.removeLocation = removeLocation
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
    public func render(url: String, filename: String, template: String = "{url}") -> String {
        switch self {
        case .url: return url
        case .markdown:
            let alt = filename.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            let target = url.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            return "![\(alt)](<\(target)>)"
        case .html:
            func escaped(_ value: String) -> String {
                value.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "\"", with: "&quot;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            }
            return "<img src=\"\(escaped(url))\" alt=\"\(escaped(filename))\" />"
        case .custom:
            // Older saved settings can contain an empty template. Never turn a
            // usable link into an empty clipboard result, and preserve valid
            // templates exactly, including their intentional whitespace.
            guard Self.isValidCustomTemplate(template) else { return url }
            // Replace tokens in one pass: filenames cannot inject a second template expansion.
            let rendered = template.components(separatedBy: "{url}").map {
                $0.replacingOccurrences(of: "{filename}", with: filename)
            }.joined(separator: url)
            return Self.isValidCustomTemplate(rendered) ? rendered : url
        }
    }
}

public struct AppPreferences: Codable, Equatable, Sendable {
    public var defaultDestinationID: UUID?
    public var outputFormat: OutputFormat
    public var outputTemplate: String
    public var copyAfterUpload: Bool
    public var thumbnailBudgetBytes: Int64
    public var updatedAt: Date
    public init(defaultDestinationID: UUID? = nil, outputFormat: OutputFormat = .url,
                outputTemplate: String = "{url}", copyAfterUpload: Bool = true,
                thumbnailBudgetBytes: Int64 = 100 * 1024 * 1024, updatedAt: Date = .now) {
        self.defaultDestinationID = defaultDestinationID; self.outputFormat = outputFormat
        self.outputTemplate = outputTemplate; self.copyAfterUpload = copyAfterUpload
        self.thumbnailBudgetBytes = thumbnailBudgetBytes; self.updatedAt = updatedAt
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.defaultDestinationID == rhs.defaultDestinationID && lhs.outputFormat == rhs.outputFormat
            // Templates are literal output data, not display names. Swift's
            // canonical Unicode equality would discard byte-changing edits.
            && lhs.outputTemplate.utf8.elementsEqual(rhs.outputTemplate.utf8)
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
    case copyAfterUpload(Bool)
    case thumbnailBudgetBytes(Int64)

    public static func changes(from oldValue: AppPreferences, to value: AppPreferences) -> [Self] {
        var changes: [Self] = []
        if oldValue.defaultDestinationID != value.defaultDestinationID { changes.append(.defaultDestinationID(value.defaultDestinationID)) }
        if oldValue.outputFormat != value.outputFormat { changes.append(.outputFormat(value.outputFormat)) }
        if !oldValue.outputTemplate.utf8.elementsEqual(value.outputTemplate.utf8) { changes.append(.outputTemplate(value.outputTemplate)) }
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
    public var url: String
    public var remoteID: String?
    public var thumbnailName: String?
    public var thumbnailPurgedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), destinationID: UUID, destinationName: String, pluginID: String,
                filename: String, mimeType: String, byteCount: Int64, url: String,
                remoteID: String? = nil, thumbnailName: String? = nil,
                thumbnailPurgedAt: Date? = nil, createdAt: Date = .now,
                updatedAt: Date = .now, deletedAt: Date? = nil) {
        self.id = id; self.destinationID = destinationID; self.destinationName = destinationName
        self.pluginID = pluginID; self.filename = filename; self.mimeType = mimeType
        self.byteCount = byteCount; self.url = url; self.remoteID = remoteID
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
    public var createdAt: Date
    public var updatedAt: Date
    public var transferSessionID: String?
    /// Local retry identity. Older persisted jobs without this field use their
    /// job ID until an explicit retry assigns a new attempt.
    public var attemptID: UUID?
    public var executionAttemptID: UUID { attemptID ?? id }
    public init(id: UUID = UUID(), batchID: UUID = UUID(), position: Int = 0,
                destination: Destination, pluginVersion: String, filename: String,
                stagedFileName: String, objectKey: String, state: UploadState = .queued,
                progress: Double = 0, errorMessage: String? = nil, resultURL: String? = nil,
                createdAt: Date = .now, updatedAt: Date = .now, transferSessionID: String? = nil,
                attemptID: UUID? = nil, uploadFilename: String? = nil) {
        self.id = id; self.batchID = batchID; self.position = position; self.destination = destination
        self.pluginVersion = pluginVersion; self.filename = filename; self.stagedFileName = stagedFileName
        self.uploadFilename = uploadFilename
        self.objectKey = objectKey; self.state = state; self.progress = progress
        self.errorMessage = errorMessage; self.resultURL = resultURL
        self.createdAt = createdAt; self.updatedAt = updatedAt
        self.transferSessionID = transferSessionID
        self.attemptID = attemptID
    }
}

public struct LibrarySnapshot: Codable, Sendable {
    public var destinations: [Destination]
    public var records: [UploadRecord]
    public var jobs: [UploadJob]
    public var preferences: AppPreferences
    public init(destinations: [Destination] = [], records: [UploadRecord] = [],
                jobs: [UploadJob] = [], preferences: AppPreferences = .init()) {
        self.destinations = destinations; self.records = records; self.jobs = jobs; self.preferences = preferences
    }
}
