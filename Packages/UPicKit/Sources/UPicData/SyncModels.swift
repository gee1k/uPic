import UPicLocalization
import Foundation

/// Preconditions for a user-initiated destination save. Revision checks protect
/// local LibraryStore writers; they are not a cross-device CloudKit compare-and-swap.
public enum DestinationSaveIntent: Sendable, Equatable {
    case create
    case update(expectedRevision: UUID)
}

public enum LibraryError: Error, LocalizedError, Sendable, Equatable {
    case unavailableAppGroup
    case unsupportedSchema(Int)
    case invalidFileName
    case invalidThumbnail
    case accountChanged
    case database(Int32)
    case unreadableLibrary
    case missingLegacyCredentials
    case migrationRequiresMainApp
    case destinationAlreadyExists
    case destinationNotFound
    case destinationDeleted
    case destinationConflict

    public var errorDescription: String? {
        switch self {
        case .unavailableAppGroup: L10n.tr("无法访问 uPic 的共享存储空间。")
        case .unsupportedSchema(let version): L10n.tr("此资料库的版本（\(version)）暂不支持，原数据已保留。")
        case .invalidFileName: L10n.tr("文件引用无效。")
        case .invalidThumbnail: L10n.tr("缩略图无效或超过允许的大小。")
        case .accountChanged: L10n.tr("iCloud 账户已改变，请重新打开当前操作。")
        case .database, .unreadableLibrary: L10n.tr("无法读取或保存资料库，原数据已保留。")
        case .missingLegacyCredentials: L10n.tr("旧配置中的部分访问凭据暂时无法读取。原资料库已保留，请在原设备解锁后重新打开 uPic。")
        case .migrationRequiresMainApp: L10n.tr("请先打开 uPic 完成资料库升级，再使用分享扩展。")
        case .destinationAlreadyExists: L10n.tr("此上传目标已存在，请重新打开后再修改。")
        case .destinationNotFound: L10n.tr("此上传目标已不存在，无法保存修改。")
        case .destinationDeleted: L10n.tr("此上传目标已被删除，无法保存修改。")
        case .destinationConflict: L10n.tr("此上传目标已在另一处更新，请重新打开后再修改。")
        }
    }
}

/// Observations of Apple's mirroring events. A successful export is not an acknowledgement
/// from another device. Local saves work independently of these events.
public struct LibrarySyncStatus: Sendable, Equatable {
    public enum Phase: Sendable { case localOnly, waitingForAccount, ready, syncing, error }
    public var phase: Phase
    public var lastExport: Date?
    public var lastImport: Date?
    public var message: String?
    public init(phase: Phase = .localOnly, lastExport: Date? = nil, lastImport: Date? = nil, message: String? = nil) {
        self.phase = phase; self.lastExport = lastExport; self.lastImport = lastImport; self.message = message
    }
}
