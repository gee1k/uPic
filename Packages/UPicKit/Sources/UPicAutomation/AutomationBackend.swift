import Foundation
import UPicDomain

public struct AutomationBackendStatus: Sendable, Equatable {
    public let appVersion: String
    public let canUpload: Bool
    public let isPro: Bool
    public let remainingTrialDays: Int
    public let entitlementStatus: String
    public let defaultDestinationID: String?
    public let defaultDestinationName: String?
    public let defaultLinkFormat: String
    public let encodeURLPath: Bool
    public let destinationCount: Int
    public let historyCount: Int

    public init(
        appVersion: String,
        canUpload: Bool,
        isPro: Bool,
        remainingTrialDays: Int,
        entitlementStatus: String,
        defaultDestinationID: String?,
        defaultDestinationName: String?,
        defaultLinkFormat: String,
        encodeURLPath: Bool,
        destinationCount: Int,
        historyCount: Int
    ) {
        self.appVersion = appVersion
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
    }
}

/// Host bridge connecting `AutomationEngine` to the live uPic app (`AppModel` /
/// `UPicEngine` / `LibraryStore` / `Entitlements`) or a deterministic test double.
public protocol AutomationBackend: Sendable {
    func statusSnapshot() async throws -> AutomationBackendStatus
    func listDestinations() async throws -> [AutomationDestinationSummary]
    func searchHistory(
        query: String?,
        destinationHint: String?,
        fileType: AutomationHistoryFileType,
        order: AutomationHistoryOrder,
        limit: Int,
        offset: Int
    ) async throws -> AutomationHistorySearchResult
    func formatLinks(
        urls: [String],
        filenames: [String],
        recordIDs: [UUID],
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        destinationHint: String?
    ) async throws -> AutomationFormatResult
    func uploadStagedFiles(
        _ inputs: [AutomationStagedInput],
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult
    func uploadRemoteURLs(
        _ urls: [URL],
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult
    func uploadClipboard(
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult
    func setDefaultDestination(
        destinationHint: String?,
        defaultLinkFormat: AutomationLinkFormatOption?
    ) async throws -> AutomationSetDefaultResult
    func reuploadRecord(
        recordID: UUID,
        destinationHint: String,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadItemResult
    func deleteHistoryRecord(
        recordID: UUID,
        alsoDeleteRemote: Bool,
        requireUserConfirmation: Bool
    ) async throws -> AutomationDeleteResult
}
