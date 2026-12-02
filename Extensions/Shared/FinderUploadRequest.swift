import Foundation

/// Validated local selection stored in the private App Group inbox. The public
/// URL carries only a random receipt; it never authorizes arbitrary file paths.
struct FinderUploadRequest: Equatable, Sendable {
    static let maximumFiles = 100
    static let maximumPathBytes = 4_096
    static let maximumPayloadBytes = 65_536
    static let maximumURLBytes = 256
    let id: UUID
    let files: [URL]

    static func isRequest(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "upic" && url.host?.lowercased() == "finder-upload"
    }

    init(files: [URL], id: UUID = UUID()) throws {
        guard !files.isEmpty, files.count <= Self.maximumFiles else { throw InvalidRequest.selection }
        var seen = Set<URL>()
        self.files = try files.compactMap { file in
            guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost",
                  file.user == nil, file.password == nil, file.port == nil,
                  file.query == nil, file.fragment == nil else { throw InvalidRequest.selection }
            try Self.validate(path: file.path)
            let normalized = file.standardizedFileURL
            guard normalized.path != "/" else { throw InvalidRequest.selection }
            return seen.insert(normalized).inserted ? normalized : nil
        }
        self.id = id
        guard try JSONEncoder().encode(self.files.map(\.path)).count <= Self.maximumPayloadBytes else {
            throw InvalidRequest.tooLarge
        }
    }

    /// Only the producer holding a matching private inbox record can initiate an upload.
    static func receiptURL(id: UUID) -> URL {
        var components = URLComponents()
        components.scheme = "upic"
        components.host = "finder-upload"
        components.queryItems = [.init(name: "v", value: "2"), .init(name: "request", value: id.uuidString)]
        return components.url!
    }

    /// Rejects legacy path-bearing URLs, extra parameters and ambiguous routes.
    static func receiptID(from url: URL) throws -> UUID {
        guard url.absoluteString.utf8.count <= maximumURLBytes else { throw InvalidRequest.tooLarge }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "upic", components.host == "finder-upload",
              components.path.isEmpty, components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil,
              let items = components.queryItems, items.count == 2,
              Set(items.map(\.name)) == ["v", "request"],
              items.first(where: { $0.name == "v" })?.value == "2",
              let value = items.first(where: { $0.name == "request" })?.value,
              let id = UUID(uuidString: value) else { throw InvalidRequest.route }
        return id
    }

    static func validate(path: String) throws {
        guard path.hasPrefix("/"), path != "/", !path.utf8.contains(0),
              path.utf8.count <= maximumPathBytes else { throw InvalidRequest.selection }
    }

    enum InvalidRequest: Error { case route, payload, selection, tooLarge }
}
