import Foundation

/// Local admission metadata, with no file paths, result URLs or credentials.
/// The main app can discover uploads that finish before it launches or polls.
public struct ShareNotificationReceipt: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let generation: UUID
    public let jobIDs: [UUID]
    public let createdAt: Date
    public init(id: UUID = UUID(), generation: UUID, jobIDs: [UUID], createdAt: Date = .now) {
        self.id = id; self.generation = generation; self.jobIDs = jobIDs; self.createdAt = createdAt
    }
}

/// Atomic App Group handoff survives extension termination and host cold start.
/// Each receipt has its own file, so simultaneous share processes never rewrite
/// a common index or lose one another's admissions.
public struct ShareNotificationInbox: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    public func write(_ receipt: ShareNotificationReceipt) throws {
        guard !receipt.jobIDs.isEmpty, receipt.jobIDs.count <= 10_000,
              Set(receipt.jobIDs).count == receipt.jobIDs.count else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = file(for: receipt.id)
        try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func pending() throws -> [ShareNotificationReceipt] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        return urls.compactMap { url in
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? .max) <= 1_048_576,
                  let data = try? Data(contentsOf: url), let receipt = try? JSONDecoder().decode(ShareNotificationReceipt.self, from: data),
                  receipt.id == id, !receipt.jobIDs.isEmpty, receipt.jobIDs.count <= 10_000,
                  Set(receipt.jobIDs).count == receipt.jobIDs.count else { return nil }
            return receipt
        }.sorted { $0.createdAt < $1.createdAt }
    }

    public func remove(_ id: UUID) throws {
        let url = file(for: id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func file(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    public static func wakeURL(for id: UUID) -> URL {
        URL(string: "upic://upload-notification?receipt=" + id.uuidString)!
    }

    /// Only identifies a receipt already present inside the sandbox's App Group;
    /// the caller never trusts job IDs or paths supplied through a custom URL.
    public static func receiptID(from url: URL) -> UUID? {
        guard url.scheme == "upic", url.host == "upload-notification", url.path.isEmpty,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.fragment == nil, components.user == nil, components.password == nil, components.port == nil, let items = components.queryItems, items.count == 1,
              items[0].name == "receipt", let value = items[0].value else { return nil }
        return UUID(uuidString: value)
    }
}
