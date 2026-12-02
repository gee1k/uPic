import UPicLocalization
import Foundation

/// Validation at the Finder boundary only. The host owns file accessibility,
/// regular-file checks, staging, account selection, and upload admission.
enum FinderUploadSelection {
    static let maximumCount = 100
    static let hostBundleIdentifier = "com.svend.uPic.macos"

    /// Preserve Finder's original URL objects and order for Launch Services;
    /// never rebuild them from paths, custom URLs, or shared preferences.
    static func files(from selection: [URL]?) throws -> [URL] {
        guard let selection, !selection.isEmpty else { return [] }
        guard selection.count <= maximumCount else { throw SelectionError.tooMany }
        var seen = Set<URL>()
        return try selection.compactMap { url in
            guard url.isFileURL,
                  url.host == nil || url.host == "" || url.host == "localhost",
                  url.query == nil, url.fragment == nil else { throw SelectionError.invalidURL }
            return seen.insert(url).inserted ? url : nil
        }
    }

    /// An embedded extension must address its own containing app. Do not fall
    /// back to a bundle-ID lookup, which could route to a different installation.
    static func containingApplication(for extensionURL: URL) -> URL? {
        guard extensionURL.isFileURL, extensionURL.pathExtension == "appex" else { return nil }
        let plugins = extensionURL.deletingLastPathComponent()
        let contents = plugins.deletingLastPathComponent()
        let application = contents.deletingLastPathComponent()
        guard plugins.lastPathComponent == "PlugIns", contents.lastPathComponent == "Contents",
              application.pathExtension == "app" else { return nil }
        return application
    }

    /// Validate Launch Services' returned process identity without trying to
    /// open a containing-app Bundle inside the extension's separate sandbox.
    /// The exact embedding path is already selected before native dispatch.
    static func isExpectedApplication(bundleIdentifier: String?, bundleURL: URL?, expectedApplication: URL) -> Bool {
        guard bundleIdentifier == hostBundleIdentifier, let bundleURL, bundleURL.isFileURL,
              expectedApplication.isFileURL else { return false }
        return bundleURL.standardizedFileURL.resolvingSymlinksInPath()
            == expectedApplication.standardizedFileURL.resolvingSymlinksInPath()
    }

    enum SelectionError: LocalizedError {
        case tooMany, invalidURL
        var errorDescription: String? {
            switch self {
            case .tooMany: L10n.tr("一次最多上传 100 个文件，请分批选择。")
            case .invalidURL: L10n.tr("没有收到有效的本机文件，请重新在访达中选择。")
            }
        }
    }
}
