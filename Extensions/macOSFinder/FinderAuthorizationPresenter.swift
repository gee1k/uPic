import UPicLocalization
import AppKit

/// Finder selection alone does not grant file access. Ask once for its exact
/// immediate folder and reuse only that explicit permission on later actions.
@MainActor final class FinderAuthorizationPresenter: NSObject, NSOpenSavePanelDelegate {
    private let access: FinderFolderAccess
    private var panel: NSOpenPanel?
    private var leases: [FinderAccessLease] = []
    private var completion: ((Result<FinderAccessLease, Error>?) -> Void)?
    private var expectedFolder: URL?
    private weak var ownerWindow: NSWindow?

    override init() {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        access = FinderFolderAccess(storage: root.appendingPathComponent("Finder Permissions/folders.json"))
        super.init()
    }

    func authorize(_ files: [URL], window: NSWindow? = nil, completion: @escaping (Result<FinderAccessLease, Error>?) -> Void) {
        // A second menu click must not replace an in-flight consent operation.
        guard self.completion == nil else { return }
        guard files.contains(where: { !$0.hasDirectoryPath }) else {
            completion(.failure(FinderFolderAuthorization.AccessError.invalidFile))
            return
        }
        self.completion = completion
        ownerWindow = window
        do { authorizeNext(try FinderFolderAuthorization.folders(for: files), files: files) }
        catch { finish(.failure(error)) }
    }

    private func authorizeNext(_ folders: [URL], files: [URL]) {
        guard let folder = folders.first else {
            let held = leases
            leases = []
            // Check the complete batch off MainActor after permission is available and
            // before any document is delivered. No file contents are read.
            Task.detached(priority: .userInitiated) { [weak self, files, held] in
                let validationError: (any Error)?
                do {
                    try FinderFolderAuthorization.validateRegularFiles(files)
                    validationError = nil
                } catch {
                    validationError = error
                }
                await MainActor.run {
                    guard let self else {
                        held.forEach { $0.release() }
                        return
                    }
                    if let validationError {
                        held.forEach { $0.release() }
                        self.finish(.failure(validationError))
                    } else {
                        self.finish(.success(FinderAccessLease { held.forEach { $0.release() } }))
                    }
                }
            }
            return
        }
        let remaining = Array(folders.dropFirst())
        if let lease = access.acquire(folder: folder) {
            leases.append(lease)
            authorizeNext(remaining, files: files)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let picker = NSOpenPanel()
        picker.title = L10n.tr("允许访达上传")
        picker.message = L10n.tr("允许 uPic 读取“\(folder.lastPathComponent)”中的文件，以便上传刚才的选择。此文件夹以后无需重复确认。")
        picker.prompt = L10n.tr("允许访问")
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = false
        picker.resolvesAliases = false
        picker.directoryURL = folder
        expectedFolder = folder
        picker.delegate = self
        panel = picker
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.panel = nil
            guard response == .OK, let chosen = picker.url else { self.finish(nil); return }
            do {
                self.leases.append(try self.access.saveGrant(chosen, expected: folder))
                self.authorizeNext(remaining, files: files)
            } catch { self.finish(.failure(error)) }
        }
        if let ownerWindow { picker.beginSheetModal(for: ownerWindow, completionHandler: respond) }
        else { picker.begin(completionHandler: respond) }
    }

    private func finish(_ result: Result<FinderAccessLease, Error>?) {
        expectedFolder = nil
        ownerWindow = nil
        leases.forEach { $0.release() }; leases = []
        let callback = completion; completion = nil
        callback?(result)
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard let expectedFolder, FinderFolderAuthorization.accepts(url, expected: expectedFolder) else {
            throw FinderFolderAuthorization.AccessError.wrongFolder
        }
    }
}
