import Foundation
import SwiftData

// Optional properties and the absence of uniqueness constraints make the cloud
// schema compatible with SwiftData's CloudKit mirroring. Domain values are
// decoded and validated by LibraryStore before leaving a transaction.
@Model final class NativeDestination {
    var id: UUID?
    @Attribute(.allowsCloudEncryption) var value: Data?
    var deletedAt: Date?
    init() { id = nil; value = nil; deletedAt = nil }
}

@Model final class NativeRecord {
    var id: UUID?
    var value: Data?
    var deletedAt: Date?
    var thumbnailPurgedAt: Date?
    var thumbnailByteCount: Int64?
    @Attribute(.externalStorage) var thumbnail: Data?
    init() { id = nil; value = nil; deletedAt = nil; thumbnailPurgedAt = nil; thumbnailByteCount = nil; thumbnail = nil }
}

@Model final class NativePreferences {
    var key: String?
    var value: Data?
    init() { key = nil; value = nil }
}

@Model final class NativeJob {
    var id: UUID?
    var value: Data?
    var completionRecord: Data?
    @Attribute(.externalStorage) var completionThumbnail: Data?
    init() { id = nil; value = nil; completionRecord = nil; completionThumbnail = nil }
}

@Model final class NativeMetadata {
    var key: String?
    var value: Data?
    init() { key = nil; value = nil }
}
