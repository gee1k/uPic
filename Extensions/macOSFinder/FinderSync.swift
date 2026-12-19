import UPicLocalization
import AppKit
import FinderSync
import os

/// Lightweight Finder menu adapter. No credentials, network, database, remote
/// files, or second upload engine live in this process.
final class FinderSync: FIFinderSync {
    private static let logger = Logger(subsystem: "com.svend.uPic.macos.FinderExtension", category: "Handoff")
    @MainActor private static let failurePresenter = FinderFailurePresenter()
    @MainActor private static let menuIcon: NSImage = {
        if let icon = Bundle(for: FinderSync.self).image(forResource: "FinderMenuIcon") {
            let copy = icon.copy() as? NSImage ?? icon
            copy.size = NSSize(width: 16, height: 16)
            copy.isTemplate = false
            return copy
        }
        return MacUploadGlyph.image(size: 16, template: false)
    }()
    override init() {
        super.init()
        let principal = Bundle(for: FinderSync.self)
        Self.logger.info("Extension started: main=\(Bundle.main.bundleURL.path, privacy: .public) mainID=\(Bundle.main.bundleIdentifier ?? "nil", privacy: .public) principal=\(principal.bundleURL.path, privacy: .public) principalID=\(principal.bundleIdentifier ?? "nil", privacy: .public)")
        // This only defines where Finder may offer the menu. It does not grant
        // file access or scan the filesystem. No badge/observation callbacks are
        // implemented. Root covers personal folders and mounted volumes alike.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/", isDirectory: true)]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let selection = FIFinderSyncController.default().selectedItemURLs(),
              selection.contains(where: { !$0.hasDirectoryPath }) else { return nil }
        let menu = NSMenu(title: "uPic")
        let item = NSMenuItem(title: L10n.tr("通过 uPic 上传"), action: #selector(uploadSelection(_:)), keyEquivalent: "")
        item.target = self
        item.image = MainActor.assumeIsolated { Self.menuIcon }
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
        #endif
        item.identifier = NSUserInterfaceItemIdentifier("upic.finder.upload")
        menu.addItem(item)
        return menu
    }

    @objc private func uploadSelection(_ sender: NSMenuItem) {
        // Re-read in the action: Apple's selection API is valid only during a
        // menu callback/action, and a cached selection can outlive its consent.
        do {
            let files = try FinderUploadSelection.files(from: FIFinderSyncController.default().selectedItemURLs())
            guard files.contains(where: { !$0.hasDirectoryPath }) else { return }
            // A principal class is a stronger identity than the process's main
            // bundle when the extension loader/debug trampoline hosts the class.
            // Both candidates must still be our signed embedded extension.
            let principal = Bundle(for: FinderSync.self)
            let bundles = [principal, Bundle.main]
            guard let ownBundle = bundles.first(where: { $0.bundleIdentifier == "com.svend.uPic.macos.FinderExtension" }),
                  let application = FinderUploadSelection.containingApplication(for: ownBundle.bundleURL) else {
                Self.logger.error("Host lookup failed: no recognized embedded extension bundle or invalid container layout")
                presentFailure(L10n.tr("无法找到此访达扩展对应的 uPic，请重新安装应用。"))
                return
            }
            // Reading Bundle(url: application) here is not a valid permission
            // preflight: the extension has its own sandbox, which can hide its
            // enclosing host's Info.plist. Launch Services opens the exact URL;
            // its returned running-process identity is checked below instead.
            // The private App Group receipt freezes the user's Finder action.
            // The wake URL contains only its single-use identifier.
            let request = try FinderUploadInbox.shared().submit(files: files)
            Self.dispatch(request, to: application)
        } catch {
            presentFailure(error.localizedDescription)
        }
    }

    private static func dispatch(_ request: URL, to application: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        configuration.activates = false
        configuration.arguments = ["--background-upload"]
        // Only the opaque receipt identifier travels through this URL.
        // File paths remain in the shared inbox until the host claims them.
        NSWorkspace.shared.open([request], withApplicationAt: application, configuration: configuration) { opened, error in
            if let error {
                let failure = error as NSError
                Self.logger.error("Native document-open dispatch failed: domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
                var underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError
                var visited = Set<ObjectIdentifier>()
                while let reason = underlying, visited.insert(ObjectIdentifier(reason)).inserted {
                    Self.logger.error("Native document-open underlying failure: domain=\(reason.domain, privacy: .public) code=\(reason.code, privacy: .public)")
                    underlying = reason.userInfo[NSUnderlyingErrorKey] as? NSError
                }
                DispatchQueue.main.async {
                    Self.showFailure(L10n.tr("无法将所选文件交给 uPic。请确认应用已完整安装，打开后再试一次。"))
                }
                return
            }
            guard FinderUploadSelection.isExpectedApplication(bundleIdentifier: opened?.bundleIdentifier,
                bundleURL: opened?.bundleURL, expectedApplication: application) else {
                Self.logger.error("Native document-open returned an unexpected application identity: bundleID=\(opened?.bundleIdentifier ?? "nil", privacy: .public)")
                DispatchQueue.main.async {
                    Self.showFailure(L10n.tr("所选文件未交给对应的 uPic 应用。请关闭其他版本，重新打开已安装的应用后再试。"))
                }
                return
            }
            Self.logger.info("Native document-open dispatch succeeded for expected host")
        }
    }

    private func presentFailure(_ message: String) {
        DispatchQueue.main.async { Self.showFailure(message) }
    }
    @MainActor private static func showFailure(_ message: String) {
        failurePresenter.show(message)
    }
}

/// Own the alert until dismissal; opening an NSAlert window without retaining
/// its controller can disappear immediately or leave an inactive modal panel.
@MainActor private final class FinderFailurePresenter: NSObject {
    private var alert: NSAlert?

    func show(_ message: String) {
        alert?.window.close()
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSAlert()
        panel.messageText = L10n.tr("无法开始上传")
        panel.informativeText = message
        let done = panel.addButton(withTitle: L10n.tr("好"))
        done.target = self
        done.action = #selector(dismiss)
        alert = panel
        // An extension alert must not leave the Finder action blocked in a
        // nested modal loop. Display the panel explicitly, with an ordinary OK
        // dismissal, after the action has returned to Finder.
        panel.layout()
        panel.window.center()
        panel.window.makeKeyAndOrderFront(nil)
    }

    @objc private func dismiss() {
        alert?.window.close()
        alert = nil
    }
}
