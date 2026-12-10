import Foundation
import UPicDomain
import UPicLocalization

public enum AutomationErrorCode: String, Codable, Sendable, Equatable {
    case proRequired = "PRO_REQUIRED"
    case permissionDenied = "PERMISSION_DENIED"
    case pathNotAuthorized = "PATH_NOT_AUTHORIZED"
    case sensitivePathBlocked = "SENSITIVE_PATH_BLOCKED"
    case invalidArgument = "INVALID_ARGUMENT"
    case notFound = "NOT_FOUND"
    case destinationNotReady = "DESTINATION_NOT_READY"
    case uploadFailed = "UPLOAD_FAILED"
    case remoteDeleteCancelled = "REMOTE_DELETE_CANCELLED"
    case payloadTooLarge = "PAYLOAD_TOO_LARGE"
    case libraryUnavailable = "LIBRARY_UNAVAILABLE"
    case internalError = "INTERNAL_ERROR"
}

public struct AutomationError: LocalizedError, Sendable, Equatable {
    public let code: AutomationErrorCode
    public let message: String

    public init(_ code: AutomationErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}

public struct AutomationPermissions: Codable, Equatable, Sendable {
    public var allowClipboardUpload: Bool
    public var allowConfigurationMutation: Bool
    public var allowHistoryDeletion: Bool
    public var allowRemoteDeletion: Bool
    public var confirmRemoteDeletion: Bool

    public init(
        allowClipboardUpload: Bool = false,
        allowConfigurationMutation: Bool = false,
        allowHistoryDeletion: Bool = false,
        allowRemoteDeletion: Bool = false,
        confirmRemoteDeletion: Bool = true
    ) {
        self.allowClipboardUpload = allowClipboardUpload
        self.allowConfigurationMutation = allowConfigurationMutation
        self.allowHistoryDeletion = allowHistoryDeletion
        self.allowRemoteDeletion = allowRemoteDeletion
        self.confirmRemoteDeletion = confirmRemoteDeletion
    }
}

public struct AutomationConfiguration: Codable, Equatable, Sendable {
    public static let defaultPort: UInt16 = 27419

    public var enabled: Bool
    public var port: UInt16
    public var permissions: AutomationPermissions

    public init(
        enabled: Bool = false,
        port: UInt16 = AutomationConfiguration.defaultPort,
        permissions: AutomationPermissions = .init()
    ) {
        self.enabled = enabled
        self.port = port
        self.permissions = permissions
    }
}

public struct AutomationAuthorizedFolder: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var path: String
    public var displayName: String
    public var bookmarkData: Data
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        path: String,
        displayName: String,
        bookmarkData: Data,
        addedAt: Date = .now
    ) {
        self.id = id
        self.path = path
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.addedAt = addedAt
    }
}

public struct AutomationAuditEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var source: String
    public var tool: String
    public var summary: String
    public var succeeded: Bool
    public var errorCode: String?
    public var durationMs: Int

    public init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        source: String,
        tool: String,
        summary: String,
        succeeded: Bool,
        errorCode: String? = nil,
        durationMs: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.tool = tool
        self.summary = summary
        self.succeeded = succeeded
        self.errorCode = errorCode
        self.durationMs = durationMs
    }
}

public struct AutomationConnectionInfo: Codable, Equatable, Sendable {
    public var version: Int
    public var enabled: Bool
    public var host: String
    public var port: UInt16
    public var token: String?
    public var pid: Int32
    public var updatedAt: Date

    public init(
        version: Int = 1,
        enabled: Bool,
        host: String = "127.0.0.1",
        port: UInt16,
        token: String?,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        updatedAt: Date = .now
    ) {
        self.version = version
        self.enabled = enabled
        self.host = host
        self.port = port
        self.token = token
        self.pid = pid
        self.updatedAt = updatedAt
    }
}

public enum AutomationLinkFormatOption: String, Codable, CaseIterable, Sendable {
    case appDefault = "app_default"
    case url
    case markdown
    case html
    case custom

    public func resolve(preferences: AppPreferences) -> OutputFormat {
        switch self {
        case .appDefault: preferences.outputFormat
        case .url: .url
        case .markdown: .markdown
        case .html: .html
        case .custom: .custom
        }
    }
}

public enum AutomationHistoryFileType: String, Codable, CaseIterable, Sendable {
    case all, images, videos, files
}

public enum AutomationHistoryOrder: String, Codable, CaseIterable, Sendable {
    case newest, oldest, filename
}

public struct AutomationStagedInput: Sendable, Equatable {
    public let displayPath: String
    public let filename: String
    public let localURL: URL

    public init(displayPath: String, filename: String, localURL: URL) {
        self.displayPath = displayPath
        self.filename = filename
        self.localURL = localURL
    }
}

public struct AutomationStatusSummary: Codable, Equatable, Sendable {
    public var appVersion: String
    public var protocolVersion: String
    public var canUpload: Bool
    public var isPro: Bool
    public var remainingTrialDays: Int
    public var entitlementStatus: String
    public var defaultDestinationID: String?
    public var defaultDestinationName: String?
    public var defaultLinkFormat: String
    public var encodeURLPath: Bool
    public var destinationCount: Int
    public var historyCount: Int
    public var authorizedFolderCount: Int
    public var permissions: AutomationPermissions

    public init(
        appVersion: String,
        protocolVersion: String,
        canUpload: Bool,
        isPro: Bool,
        remainingTrialDays: Int,
        entitlementStatus: String,
        defaultDestinationID: String?,
        defaultDestinationName: String?,
        defaultLinkFormat: String,
        encodeURLPath: Bool,
        destinationCount: Int,
        historyCount: Int,
        authorizedFolderCount: Int,
        permissions: AutomationPermissions
    ) {
        self.appVersion = appVersion
        self.protocolVersion = protocolVersion
        self.canUpload = canUpload
        self.isPro = isPro
        self.remainingTrialDays = remainingTrialDays
        self.entitlementStatus = entitlementStatus
        self.defaultDestinationID = defaultDestinationID
        self.defaultDestinationName = defaultDestinationName
        self.defaultLinkFormat = defaultLinkFormat
        self.encodeURLPath = encodeURLPath
        self.destinationCount = destinationCount
        self.historyCount = historyCount
        self.authorizedFolderCount = authorizedFolderCount
        self.permissions = permissions
    }
}

/// Public, credential-free projection of a saved `Destination`.
/// Never contains provider configuration secrets, tokens, or keys.
public struct AutomationDestinationSummary: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var serviceName: String
    public var pluginID: String
    public var isDefault: Bool
    public var isReady: Bool
    public var readinessIssue: String?
    public var supportsRemoteDelete: Bool
    public var supportsCustomNaming: Bool
    public var urlSuffix: String
    public var imageProcessingSummary: String?

    public init(
        id: String,
        name: String,
        serviceName: String,
        pluginID: String,
        isDefault: Bool,
        isReady: Bool,
        readinessIssue: String?,
        supportsRemoteDelete: Bool,
        supportsCustomNaming: Bool,
        urlSuffix: String,
        imageProcessingSummary: String?
    ) {
        self.id = id
        self.name = name
        self.serviceName = serviceName
        self.pluginID = pluginID
        self.isDefault = isDefault
        self.isReady = isReady
        self.readinessIssue = readinessIssue
        self.supportsRemoteDelete = supportsRemoteDelete
        self.supportsCustomNaming = supportsCustomNaming
        self.urlSuffix = urlSuffix
        self.imageProcessingSummary = imageProcessingSummary
    }
}

public struct AutomationHistoryRecordSummary: Codable, Equatable, Sendable {
    public var id: String
    public var filename: String
    public var url: String
    public var formattedLink: String
    public var mimeType: String
    public var byteCount: Int64
    public var originalByteCount: Int64?
    public var uploadedByteCount: Int64?
    public var destinationID: String
    public var destinationName: String
    public var pluginID: String
    public var canDeleteRemote: Bool
    public var createdAt: Date

    public init(
        id: String,
        filename: String,
        url: String,
        formattedLink: String,
        mimeType: String,
        byteCount: Int64,
        originalByteCount: Int64?,
        uploadedByteCount: Int64?,
        destinationID: String,
        destinationName: String,
        pluginID: String,
        canDeleteRemote: Bool,
        createdAt: Date
    ) {
        self.id = id
        self.filename = filename
        self.url = url
        self.formattedLink = formattedLink
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.originalByteCount = originalByteCount
        self.uploadedByteCount = uploadedByteCount
        self.destinationID = destinationID
        self.destinationName = destinationName
        self.pluginID = pluginID
        self.canDeleteRemote = canDeleteRemote
        self.createdAt = createdAt
    }
}

public struct AutomationHistorySearchResult: Codable, Equatable, Sendable {
    public var total: Int
    public var offset: Int
    public var limit: Int
    public var records: [AutomationHistoryRecordSummary]

    public init(total: Int, offset: Int, limit: Int, records: [AutomationHistoryRecordSummary]) {
        self.total = total
        self.offset = offset
        self.limit = limit
        self.records = records
    }
}

public struct AutomationUploadItemResult: Codable, Equatable, Sendable {
    public var input: String
    public var filename: String
    public var status: String
    public var recordID: String?
    public var url: String?
    public var formattedLink: String?
    public var mimeType: String?
    public var originalByteCount: Int64?
    public var uploadedByteCount: Int64?
    public var destinationID: String?
    public var destinationName: String?
    public var errorCode: String?
    public var errorMessage: String?

    public init(
        input: String,
        filename: String,
        status: String,
        recordID: String? = nil,
        url: String? = nil,
        formattedLink: String? = nil,
        mimeType: String? = nil,
        originalByteCount: Int64? = nil,
        uploadedByteCount: Int64? = nil,
        destinationID: String? = nil,
        destinationName: String? = nil,
        errorCode: String? = nil,
        errorMessage: String? = nil
    ) {
        self.input = input
        self.filename = filename
        self.status = status
        self.recordID = recordID
        self.url = url
        self.formattedLink = formattedLink
        self.mimeType = mimeType
        self.originalByteCount = originalByteCount
        self.uploadedByteCount = uploadedByteCount
        self.destinationID = destinationID
        self.destinationName = destinationName
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }

    public var succeeded: Bool { status == "succeeded" }
}

public struct AutomationUploadBatchResult: Codable, Equatable, Sendable {
    public var destinationID: String
    public var destinationName: String
    public var linkFormat: String
    public var copiedToClipboard: Bool
    public var succeededCount: Int
    public var failedCount: Int
    public var items: [AutomationUploadItemResult]

    public init(
        destinationID: String,
        destinationName: String,
        linkFormat: String,
        copiedToClipboard: Bool,
        items: [AutomationUploadItemResult]
    ) {
        self.destinationID = destinationID
        self.destinationName = destinationName
        self.linkFormat = linkFormat
        self.copiedToClipboard = copiedToClipboard
        self.succeededCount = items.filter(\.succeeded).count
        self.failedCount = items.count - self.succeededCount
        self.items = items
    }
}

public struct AutomationFormatItem: Codable, Equatable, Sendable {
    public var url: String
    public var filename: String
    public var formatted: String
    public var recordID: String?

    public init(url: String, filename: String, formatted: String, recordID: String? = nil) {
        self.url = url
        self.filename = filename
        self.formatted = formatted
        self.recordID = recordID
    }
}

public struct AutomationFormatResult: Codable, Equatable, Sendable {
    public var linkFormat: String
    public var items: [AutomationFormatItem]
    public var combined: String

    public init(linkFormat: String, items: [AutomationFormatItem]) {
        self.linkFormat = linkFormat
        self.items = items
        self.combined = items.map(\.formatted).joined(separator: "\n")
    }
}

public struct AutomationSetDefaultResult: Codable, Equatable, Sendable {
    public var defaultDestinationID: String?
    public var defaultDestinationName: String?
    public var defaultLinkFormat: String

    public init(defaultDestinationID: String?, defaultDestinationName: String?, defaultLinkFormat: String) {
        self.defaultDestinationID = defaultDestinationID
        self.defaultDestinationName = defaultDestinationName
        self.defaultLinkFormat = defaultLinkFormat
    }
}

public struct AutomationDeleteResult: Codable, Equatable, Sendable {
    public var recordID: String
    public var deletedLocalRecord: Bool
    public var deletedRemoteObject: Bool

    public init(recordID: String, deletedLocalRecord: Bool, deletedRemoteObject: Bool) {
        self.recordID = recordID
        self.deletedLocalRecord = deletedLocalRecord
        self.deletedRemoteObject = deletedRemoteObject
    }
}

public struct AutomationToolResponse: Sendable, Equatable {
    public let isError: Bool
    public let errorCode: AutomationErrorCode?
    public let summaryText: String
    public let structured: JSONValue

    public init(isError: Bool, errorCode: AutomationErrorCode? = nil, summaryText: String, structured: JSONValue) {
        self.isError = isError
        self.errorCode = errorCode
        self.summaryText = summaryText
        self.structured = structured
    }

    public static func error(_ error: AutomationError) -> AutomationToolResponse {
        AutomationToolResponse(
            isError: true,
            errorCode: error.code,
            summaryText: error.message,
            structured: .object([
                "ok": .bool(false),
                "errorCode": .string(error.code.rawValue),
                "message": .string(error.message)
            ])
        )
    }
}
