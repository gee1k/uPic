import UPicLocalization
import AppKit
@preconcurrency import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers
import Observation
import OSLog
import UPicUI

@MainActor final class MacAppDelegate: NSObject, NSApplicationDelegate, SCContentSharingPickerObserver {
    private enum ScreenshotState { case idle, authorizing, selecting, capturing }
    private var screenshotState = ScreenshotState.idle
    private var screenshotSelection: UploadSelection?
    private var screenshotRequestID: UUID?
    private var screenshotPreparationTask: Task<Void, Never>?
    private let finderAuthorization = FinderAuthorizationPresenter()
    private var finderRequestTask: Task<Void, Never>?
    private var pendingFinderRequests: [FinderUploadRequest] = []
    let launchedForBackgroundUpload = ProcessInfo.processInfo.arguments.contains("--background-upload")
        || ((try? FinderUploadInbox.shared().hasPendingReceipt()) == true)
        || FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic").map {
            ((try? ShareNotificationInbox(directory: $0.appendingPathComponent("UploadNotifications")).pending().isEmpty) == false)
        } == true
    private(set) var receivedBackgroundUpload = false
    private(set) weak var mainWindow: NSWindow?
    private var reopenMainWindow: (() -> Void)?
    private var pendingMainWindowRequest = false

    /// An explicit request can arrive before SwiftUI installs its scene action.
    /// Keep it until registration; Finder background launches never create one.
    func installMainWindowAction(_ action: @escaping () -> Void) {
        reopenMainWindow = action
        if pendingMainWindowRequest {
            pendingMainWindowRequest = false
            action()
        }
    }

    /// Observe only the SwiftUI primary window. Sheets and system pickers must
    /// not control Dock presence, and SwiftUI retains ownership of its delegate.
    func registerMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        stopObservingMainWindow()
        mainWindow = window
        NotificationCenter.default.addObserver(self, selector: #selector(mainWindowWillClose(_:)),
            name: NSWindow.willCloseNotification, object: window)
        if window.isVisible || window.isMiniaturized { setDockVisible(true) }
    }

    @objc private func mainWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        // SwiftUI can retain and reopen this same window. Keep the weak
        // reference and observers so its draft and later closes still work.
        setDockVisible(false)
    }

    private func stopObservingMainWindow() {
        guard let mainWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: mainWindow)
    }

    private func setDockVisible(_ visible: Bool) {
        let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        if !NSApp.setActivationPolicy(policy) {
            Logger(subsystem: "com.svend.uPic.macos", category: "WindowLifecycle")
                .error("Could not change Dock visibility: \(visible, privacy: .public)")
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launch Services can cache a previous build's icon at this same app
        // path. Load the compiled AppIcon directly from this bundle's asset
        // catalog first so Liquid Glass / high-res artwork is preserved.
        if let icon = Bundle.main.image(forResource: "AppIcon") {
            NSApp.applicationIconImage = icon
        } else if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
                  let url = Bundle.main.url(forResource: (name as NSString).deletingPathExtension,
                                            withExtension: "icns"),
                  let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        SCContentSharingPicker.shared.add(self)
        MacKeyboardShortcuts.shared.start(paste: { [weak self] in self?.pasteAndUpload() },
                                         screenshot: { [weak self] in self?.captureScreenshot() })
        NSApp.registerForRemoteNotifications()
        if let model = AppEnvironment.model {
            MacUploadNotifications.shared.start(model: model, revealUploads: { [weak self] in
                AppEnvironment.model?.showUploadTasks = true
                self?.showMainWindow()
            })
        }
        Task { await AppEnvironment.model?.start() }
        // A suppressed menu-bar scene can remain in .background until a window
        // opens. Normal launch must not wait for that scene to become active.
        // AppKit identifies Services and other non-default launches before
        // their callbacks arrive. A single queued turn alone is not sufficient.
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool
        Logger(subsystem: "com.svend.uPic.macos", category: "FinderUpload")
            .info("AppKit launch mode: has default flag=\(isDefaultLaunch != nil, privacy: .public); default=\(isDefaultLaunch == true, privacy: .public); background=\(self.launchedForBackgroundUpload, privacy: .public)")
        DispatchQueue.main.async { [weak self] in
            guard let self, isDefaultLaunch != false, !launchedForBackgroundUpload,
                  !receivedBackgroundUpload else { return }
            showMainWindow()
        }
    }
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Task { await AppEnvironment.model?.refresh() }
    }
    // Launch Services asks for an untitled window during URL-only launches.
    // Window presentation belongs to the explicit launch/reopen actions above.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if (try? FinderUploadInbox.shared().hasPendingReceipt()) == true { return false }
        showMainWindow(); return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        stopObservingMainWindow()
        MacKeyboardShortcuts.shared.stop()
        screenshotPreparationTask?.cancel()
        finderRequestTask?.cancel()
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { FinderUploadRequest.isRequest($0) || ShareNotificationInbox.receiptID(from: $0) != nil }) {
            receivedBackgroundUpload = true
        }
        MacUploadNotifications.shared.receive(urls)
        for url in urls where FinderUploadRequest.isRequest(url) {
            receiveFinderRequest(url)
        }
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        guard let model = AppEnvironment.model else { showMainWindow(); return }
        // A prepared library must be ready before offering purchase access.
        // Cold launch has no account selection yet; preparation resolves its
        // current default without borrowing an old account's destination.
        guard model.snapshotGeneration == nil || readyUploadSelection(in: model) != nil else { return }
        guard let request = model.requestExternalUpload(files) else { revealPendingInteraction(); return }
        Task {
            _ = await request.value
            revealPendingInteraction()
        }
    }
    /// Only a single-use receipt created inside our App Group may enqueue a
    /// background Finder upload. Public URLs never supply file paths.
    private func receiveFinderRequest(_ url: URL) {
        do {
            let request = try FinderUploadInbox.shared().consume(url)
            pendingFinderRequests.append(request)
            guard finderRequestTask == nil else { return }
            finderRequestTask = Task { [weak self] in
                guard let self else { return }
                defer { finderRequestTask = nil }
                while !pendingFinderRequests.isEmpty, !Task.isCancelled {
                    await uploadFinderSelection(pendingFinderRequests.removeFirst())
                }
            }
        } catch {
            // A missing, expired or forged wake URL has no upload authority and
            // must not steal focus or turn external links into alert spam.
            return
        }
    }

    private func uploadFinderSelection(_ request: FinderUploadRequest) async {
        guard let model = AppEnvironment.model else { showMainWindow(); return }
        await model.prepareAutomaticSync()
        guard let selection = readyUploadSelection(in: model) else { return }
        let result = await withCheckedContinuation { continuation in
            // A visible main window may own the first-use access sheet;
            // a closed window stays closed and the picker stands alone.
            let owner = mainWindow.flatMap { $0.isVisible ? $0 : nil }
            finderAuthorization.authorize(request.files, window: owner) {
                continuation.resume(returning: $0)
            }
        }
        guard let result else { return }
        do {
            let lease = try result.get()
            defer { lease.release() }
            await model.upload(request.files, to: selection.destination, expectedGeneration: selection.generation)
            revealPendingInteraction()
            Logger(subsystem: "com.svend.uPic.macos", category: "FinderUpload")
                .info("Finder selection staged; main window visible: \(self.mainWindow?.isVisible == true, privacy: .public)")
        } catch { model.error = error.localizedDescription; showMainWindow() }
    }

    func showMainWindow(source: String = #function, line: Int = #line) {
        Logger(subsystem: "com.svend.uPic.macos", category: "FinderUpload").info("Main window requested: \(source, privacy: .public):\(line); background launch: \(self.launchedForBackgroundUpload)")
        // A menu-bar-only process must regain normal activation before its
        // primary window is presented. Minimize / Hide are not window closes.
        setDockVisible(true)
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let window = mainWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        else if let reopenMainWindow { reopenMainWindow() }
        else { pendingMainWindowRequest = true }
    }
    func chooseFiles() {
        showMainWindow()
        guard let model = AppEnvironment.model, readyUploadSelection(in: model) != nil else { return }
        model.requestFileSelection()
    }
    func pasteAndUpload() {
        guard let model = AppEnvironment.model else { showMainWindow(); return }
        guard let selection = readyUploadSelection(in: model) else { return }
        Task {
            await model.paste(selection: selection)
            revealPendingInteraction()
        }
    }
    /// Global shortcuts remain registered while menus are closed. Apply the
    /// same availability check before reading the clipboard or opening a picker.
    private func readyUploadSelection(in model: AppModel) -> UploadSelection? {
        if model.canUploadToSelectedDestination { return model.captureUploadSelection() }
        if model.snapshotGeneration == nil {
            model.error = L10n.tr("正在准备资料库，请稍后再试。")
        } else if let destination = model.selectedDestination {
            model.error = model.configurationState(for: destination).uploadIssue
        } else {
            model.error = L10n.tr("请先添加并选择一个上传目标。")
        }
        showMainWindow()
        return nil
    }
    private func revealPendingInteraction() {
        if AppEnvironment.model?.showPro == true || AppEnvironment.model?.error != nil { showMainWindow() }
    }
    @objc func uploadFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else {
            error.pointee = L10n.tr("没有收到可上传的文件。") as NSString; return
        }
        // Services is a system-initiated upload just like the Finder receipt.
        // Suppress initial window presentation; missing configuration or access
        // still reveals the ordinary actionable error / Pro surface below.
        receivedBackgroundUpload = true
        guard let model = AppEnvironment.model else {
            error.pointee = L10n.tr("无法打开 uPic 资料库，请打开 uPic 查看错误。") as NSString
            showMainWindow()
            return
        }
        // Reject incomplete or unavailable targets before requesting URL objects
        // from the service pasteboard. Cold launch still prepares its default.
        guard model.snapshotGeneration == nil || readyUploadSelection(in: model) != nil else {
            error.pointee = (model.error ?? L10n.tr("请先在 uPic 中添加并选择一个上传目标。")) as NSString
            return
        }
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else {
            error.pointee = L10n.tr("没有收到可上传的文件。") as NSString; return
        }
        guard let request = model.requestExternalUpload(urls) else {
            error.pointee = (model.error ?? L10n.tr("没有收到可上传的文件。")) as NSString
            showMainWindow()
            return
        }
        Task {
            _ = await request.value
            revealPendingInteraction()
        }
    }
    func captureScreenshot() {
        guard screenshotState == .idle else { return }
        guard let model = AppEnvironment.model else { showMainWindow(); return }
        guard let selection = readyUploadSelection(in: model) else { return }
        let request = UUID()
        screenshotRequestID = request
        screenshotSelection = selection
        screenshotState = .authorizing
        observeScreenshotPreparationAccount(model, request: request)
        screenshotPreparationTask = Task { [weak self] in
            let allowed = await model.authorizeFilePreparation(selection)
            guard let self, screenshotRequestID == request else { return }
            screenshotPreparationTask = nil
            guard allowed, !Task.isCancelled, selection.generation == model.snapshotGeneration else {
                endScreenshotCapture(request: request)
                revealPendingInteraction()
                return
            }
            // No screen content is requested until access and the captured
            // target have passed the same preflight as the file/photo pickers.
            screenshotState = .selecting
            var configuration = SCContentSharingPickerConfiguration()
            configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
            SCContentSharingPicker.shared.defaultConfiguration = configuration
            SCContentSharingPicker.shared.isActive = true
            SCContentSharingPicker.shared.present()
        }
    }
    private func observeScreenshotPreparationAccount(_ model: AppModel, request: UUID) {
        withObservationTracking {
            _ = model.snapshotGeneration
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model, self.screenshotRequestID == request, self.screenshotState == .authorizing else { return }
                guard self.screenshotSelection?.generation == model.snapshotGeneration else {
                    self.endScreenshotCapture(request: request)
                    return
                }
                // A same-generation refresh must not stop preparation. Re-arm
                // for the next change while the access request is pending.
                self.observeScreenshotPreparationAccount(model, request: request)
            }
        }
    }
    private func endScreenshotCapture(request: UUID) {
        guard screenshotRequestID == request else { return }
        let hadPicker = screenshotState == .selecting || screenshotState == .capturing
        screenshotRequestID = nil
        screenshotPreparationTask?.cancel(); screenshotPreparationTask = nil
        screenshotState = .idle
        screenshotSelection = nil
        if hadPicker { SCContentSharingPicker.shared.isActive = false }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            if self.screenshotState == .selecting, let request = self.screenshotRequestID {
                self.endScreenshotCapture(request: request)
            }
        }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in
            guard self.screenshotState == .selecting, let request = self.screenshotRequestID else { return }
            self.endScreenshotCapture(request: request)
            AppEnvironment.model?.error = error.localizedDescription
            self.revealPendingInteraction()
        }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            guard self.screenshotState == .selecting, let selection = self.screenshotSelection,
                  let request = self.screenshotRequestID else { return }
            self.screenshotState = .capturing
            defer { self.endScreenshotCapture(request: request) }
            do {
                let configuration = SCStreamConfiguration()
                let width = (filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded(.up)
                let height = (filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded(.up)
                guard width.isFinite, height.isFinite, width > 0, height > 0,
                      width < CGFloat(Int.max), height < CGFloat(Int.max) else { throw MacInteractionError.invalidCapture }
                configuration.width = Int(width)
                configuration.height = Int(height)
                configuration.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(L10n.tr("截图-\(UUID().uuidString).png"))
                defer { try? FileManager.default.removeItem(at: file) }
                guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw MacInteractionError.imageWriteFailed }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw MacInteractionError.imageWriteFailed }
                await AppEnvironment.model?.upload([file], to: selection.destination, expectedGeneration: selection.generation)
            } catch { AppEnvironment.model?.error = error.localizedDescription }
            self.revealPendingInteraction()
        }
    }
}

private enum MacInteractionError: LocalizedError {
    case invalidCapture, imageWriteFailed
    var errorDescription: String? {
        switch self {
        case .invalidCapture: L10n.tr("无法取得有效的截图区域，请重新选择窗口或屏幕。")
        case .imageWriteFailed: L10n.tr("无法保存截图，请重试。")
        }
    }
}
