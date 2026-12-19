import UPicLocalization
import AppKit
import Combine
import CoreServices
@preconcurrency import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers
import Observation
import OSLog
import UPicUI

@MainActor final class MacAppDelegate: NSObject, NSApplicationDelegate, SCContentSharingPickerObserver, ObservableObject {
    private enum ScreenshotState { case idle, authorizing, selecting, capturing, awaitingExternal }
    private var screenshotState = ScreenshotState.idle
    private var screenshotSelection: UploadSelection?
    private var screenshotRequestID: UUID?
    private var screenshotPreparationTask: Task<Void, Never>?
    private var areaSelectionSession: MacAreaSelectionSession?
    private var externalScreenshotWatchTask: Task<Void, Never>?
    private var lastScreenshotChangeCount: Int?
    private var choosingStandaloneFiles = false
    @Published var showingRemoteURLSheet = false
    private let finderAuthorization = FinderAuthorizationPresenter()
    private var finderRequestTask: Task<Void, Never>?
    private var pendingFinderRequests: [FinderUploadRequest] = []
    let launchedForBackgroundUpload = ProcessInfo.processInfo.arguments.contains("--background-upload")
        || ProcessInfo.processInfo.arguments.contains("--background-service")
        || ((try? FinderUploadInbox.shared().hasPendingReceipt()) == true)
        || MacAppDelegate.hasPendingShareNotification()
    private(set) var receivedBackgroundUpload = false

    func markBackgroundUploadReceived() {
        receivedBackgroundUpload = true
    }

    private static func hasPendingShareNotification() -> Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic").map {
            ((try? ShareNotificationInbox(directory: $0.appendingPathComponent("UploadNotifications")).pending().isEmpty) == false)
        } == true
    }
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
        let isLoginItem = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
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
            MacAutomationController.shared.attach(model: model)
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
            guard let self, isDefaultLaunch != false, !isLoginItem, !launchedForBackgroundUpload,
                  !receivedBackgroundUpload else { return }
            showMainWindow()
        }
    }
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Task { await AppEnvironment.model?.refresh(includePlugins: false) }
    }
    // Launch Services asks for an untitled window during URL-only launches.
    // Window presentation belongs to the explicit launch/reopen actions above.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let hasFinderReceipt = (try? FinderUploadInbox.shared().hasPendingReceipt()) == true
        let hasShareReceipt = Self.hasPendingShareNotification()
        let currentEvent = NSAppleEventManager.shared().currentAppleEvent
        guard MacReopenPolicy.shouldShowMainWindow(
            hasPendingFinderReceipt: hasFinderReceipt,
            hasPendingShareNotification: hasShareReceipt,
            isApplicationActive: sender.isActive,
            reopenAppleEvent: currentEvent
        ) else {
            Logger(subsystem: "com.svend.uPic.macos", category: "WindowLifecycle")
                .info("Suppressed background reopen (finder=\(hasFinderReceipt, privacy: .public), share=\(hasShareReceipt, privacy: .public), active=\(sender.isActive, privacy: .public))")
            return false
        }
        showMainWindow(); return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        MacAutomationController.shared.stopForTermination()
        stopObservingMainWindow()
        MacKeyboardShortcuts.shared.stop()
        screenshotPreparationTask?.cancel()
        externalScreenshotWatchTask?.cancel()
        areaSelectionSession?.cancel()
        finderRequestTask?.cancel()
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: {
            FinderUploadRequest.isRequest($0)
                || ShareNotificationInbox.receiptID(from: $0) != nil
                || MacScreenshotCallback.parse($0) != nil
                || MacPublicURLRoute.parse($0) != nil
        }) {
            receivedBackgroundUpload = true
        }
        MacUploadNotifications.shared.receive(urls)
        for url in urls {
            if FinderUploadRequest.isRequest(url) {
                receiveFinderRequest(url)
            } else if let callback = MacScreenshotCallback.parse(url) {
                handleScreenshotCallback(callback)
            } else if let route = MacPublicURLRoute.parse(url) {
                handlePublicURLRoute(route)
            } else if url.scheme?.lowercased() == "upic",
                      ShareNotificationInbox.receiptID(from: url) == nil {
                Logger(subsystem: "com.svend.uPic.macos", category: "URLAutomation")
                    .warning("Ignored unsupported or invalid upic:// URL route (host=\(url.host ?? "", privacy: .public))")
            }
        }
        handleExternalFiles(urls)
    }

    func handleExternalFiles(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        guard let model = AppEnvironment.model else { showMainWindow(); return }
        let pluginFiles = files.filter { AppModel.isPluginPackageFileURL($0) }
        let uploadFiles = files.filter { !AppModel.isPluginPackageFileURL($0) }
        if !pluginFiles.isEmpty {
            for pluginURL in pluginFiles {
                model.requestExternalPluginInstall(pluginURL)
            }
            showMainWindow()
        }
        guard !uploadFiles.isEmpty else { return }
        // A prepared library must be ready before offering purchase access.
        // Cold launch has no account selection yet; preparation resolves its
        // current default without borrowing an old account's destination.
        guard model.snapshotGeneration == nil || readyUploadSelection(in: model) != nil else { return }
        guard let request = model.requestExternalUpload(uploadFiles) else { revealPendingInteraction(); return }
        Task {
            _ = await request.value
            revealPendingInteraction()
        }
    }

    /// Handles safe, App Sandbox-compliant public `upic://` automation routes.
    /// Local filesystem paths are never accepted via public URLs; Finder uploads
    /// remain gated by single-use private App Group receipts.
    private func handlePublicURLRoute(_ route: MacPublicURLRoute) {
        switch route {
        case .uploadClipboard:
            guard let model = AppEnvironment.model else { showMainWindow(); return }
            if model.snapshotGeneration != nil {
                pasteAndUpload()
                return
            }
            Task { @MainActor [weak self] in
                await model.prepareAutomaticSync()
                guard let self, let selection = self.readyUploadSelection(in: model) else { return }
                await model.paste(selection: selection)
                self.revealPendingInteraction()
            }
        case .screenshot:
            guard let model = AppEnvironment.model else { showMainWindow(); return }
            if model.snapshotGeneration != nil {
                captureScreenshot()
                return
            }
            Task { @MainActor [weak self] in
                await model.prepareAutomaticSync()
                self?.captureScreenshot()
            }
        case .uploadURL(let remoteURL, let targetName):
            guard let model = AppEnvironment.model else { showMainWindow(); return }
            guard let request = model.requestRemoteURLUpload(remoteURL, targetName: targetName) else {
                revealPendingInteraction()
                return
            }
            Task { @MainActor [weak self] in
                _ = await request.value
                self?.revealPendingInteraction()
            }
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
        guard !choosingStandaloneFiles, let model = AppEnvironment.model,
              let selection = readyUploadSelection(in: model) else { return }
        if let window = mainWindow, window.isVisible, !window.isMiniaturized {
            showMainWindow()
            model.requestFileSelection()
            return
        }

        // Keep a menu-only launch in accessory mode. Freeze the destination before
        // authorization just as the main window's file picker does.
        choosingStandaloneFiles = true
        Task {
            defer { choosingStandaloneFiles = false }
            guard await model.authorizeFilePreparation(selection) else { revealPendingInteraction(); return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            NSApp.activate(ignoringOtherApps: true)
            guard await panel.begin() == .OK, selection.generation == model.snapshotGeneration else { return }
            await model.upload(panel.urls, to: selection.destination, expectedGeneration: selection.generation)
            revealPendingInteraction()
        }
    }

    func uploadFromURL() {
        guard let model = AppEnvironment.model, !model.isDownloadingRemoteURL,
              readyUploadSelection(in: model) != nil else { return }
        showMainWindow()
        guard mainWindow?.attachedSheet == nil else { return }
        showingRemoteURLSheet = true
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
    func revealPendingInteraction() {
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
    func uploadDroppedImageSnapshot(_ snapshot: ClipboardImagePayload.MacImageSnapshot) {
        guard let model = AppEnvironment.model else { showMainWindow(); return }
        guard let selection = readyUploadSelection(in: model) else { return }
        Task {
            do {
                guard let payload = try await ClipboardImagePayload.decode(snapshot) else { return }
                await uploadImagePayload(payload, isScreenshot: false, using: selection, model: model)
            } catch {
                model.error = error.localizedDescription
            }
            revealPendingInteraction()
        }
    }

    func captureScreenshot() {
        // Re-triggering while waiting for a third-party app resets the stale watcher cleanly.
        if screenshotState == .awaitingExternal, let request = screenshotRequestID {
            endScreenshotCapture(request: request)
        }
        guard screenshotState == .idle else { return }
        guard let model = AppEnvironment.model else { showMainWindow(); return }
        guard let selection = readyUploadSelection(in: model) else { return }
        let tool = MacScreenshotPreferences.shared.tool
        let customTemplate = MacScreenshotPreferences.shared.customURLTemplate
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
            // No screen content or external app is invoked until access and the
            // captured target pass the same preflight as file/photo pickers.
            switch tool {
            case .area:
                startAreaScreenshot(request: request, selection: selection, model: model)
            case .systemPicker:
                screenshotState = .selecting
                var configuration = SCContentSharingPickerConfiguration()
                configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
                SCContentSharingPicker.shared.defaultConfiguration = configuration
                SCContentSharingPicker.shared.isActive = true
                SCContentSharingPicker.shared.present()
            case .cleanShotX, .shottr, .longshot, .screenFloat, .customURL:
                startExternalScreenshot(tool: tool, customTemplate: customTemplate,
                                        request: request, selection: selection, model: model)
            }
        }
    }

    private func startAreaScreenshot(request: UUID, selection: UploadSelection, model: AppModel) {
        guard MacScreenshotPreferences.hasScreenRecordingPermission() else {
            _ = MacScreenshotPreferences.requestScreenRecordingPermission()
            model.error = L10n.tr("自由框选截图需要“屏幕录制”权限。请在系统设置 → 隐私与安全性 → 录屏与系统录音中允许 uPic，或在设置中切换为“内置 · 窗口或屏幕”。")
            endScreenshotCapture(request: request)
            revealPendingInteraction()
            return
        }
        screenshotState = .selecting
        let session = MacAreaSelectionSession()
        areaSelectionSession = session
        session.begin { [weak self] selectedGlobalRect in
            guard let self, self.screenshotRequestID == request else { return }
            self.areaSelectionSession = nil
            guard let selectedGlobalRect else {
                self.endScreenshotCapture(request: request)
                return
            }
            self.screenshotState = .capturing
            Task { @MainActor [weak self] in
                guard let self, self.screenshotRequestID == request else { return }
                defer { self.endScreenshotCapture(request: request) }
                do {
                    // Let WindowServer finish removing the overlay before capturing pixels.
                    try await Task.sleep(for: .milliseconds(70))
                    let primaryHeight = NSScreen.screens.first?.frame.height
                        ?? CGDisplayBounds(CGMainDisplayID()).height
                    guard let cgRect = MacScreenshotGeometry.cgRect(
                        fromAppKitRect: selectedGlobalRect,
                        primaryScreenHeight: primaryHeight
                    ) else { throw MacInteractionError.invalidCapture }
                    let config = SCScreenshotConfiguration()
                    config.showsCursor = false
                    config.dynamicRange = .sdr
                    let output = try await SCScreenshotManager.captureScreenshot(rect: cgRect, configuration: config)
                    guard let image = output.sdrImage else { throw MacInteractionError.invalidCapture }
                    try await self.uploadCapturedImage(image, using: selection, model: model)
                } catch is CancellationError {
                    return
                } catch {
                    model.error = error.localizedDescription
                }
                self.revealPendingInteraction()
            }
        }
    }

    private func startExternalScreenshot(tool: MacScreenshotTool, customTemplate: String,
                                         request: UUID, selection: UploadSelection, model: AppModel) {
        guard let launchURL = tool.launchURL(customTemplate: customTemplate) else {
            model.error = L10n.tr("请先在设置中填写有效的第三方截图 URL Scheme。")
            endScreenshotCapture(request: request)
            revealPendingInteraction()
            return
        }
        guard NSWorkspace.shared.urlForApplication(toOpen: launchURL) != nil else {
            model.error = L10n.tr("未检测到 \(tool.title)，请先安装并在该软件中启用 URL Scheme，或切换为其他截图方式。")
            endScreenshotCapture(request: request)
            revealPendingInteraction()
            return
        }
        let initialChangeCount = NSPasteboard.general.changeCount
        screenshotState = .awaitingExternal
        guard NSWorkspace.shared.open(launchURL) else {
            model.error = L10n.tr("无法启动 \(tool.title)，请检查其安装状态后重试。")
            endScreenshotCapture(request: request)
            revealPendingInteraction()
            return
        }
        // A tool with a success callback may copy intermediate edits. Only the
        // callback declares the final image ready. Keep the same timeout.
        externalScreenshotWatchTask = Task { @MainActor [weak self] in
            if tool.usesSuccessCallback(customTemplate: customTemplate) {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.endScreenshotCapture(request: request)
                return
            }
            var lastChangeCount = initialChangeCount
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while !Task.isCancelled && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.screenshotRequestID == request,
                      self.screenshotState == .awaitingExternal else { return }
                guard selection.generation == model.snapshotGeneration else {
                    self.endScreenshotCapture(request: request)
                    return
                }
                let pasteboard = NSPasteboard.general
                let currentChangeCount = pasteboard.changeCount
                guard currentChangeCount != lastChangeCount,
                      currentChangeCount != self.lastScreenshotChangeCount else { continue }
                lastChangeCount = currentChangeCount
                let capabilities = Self.pasteboardCapabilities(for: pasteboard)
                guard capabilities.hasImage || capabilities.hasFileURL else { continue }
                if capabilities.hasImage,
                   let payload = try? await ClipboardImagePayload.readMac(from: pasteboard) {
                    guard self.screenshotRequestID == request, self.screenshotState == .awaitingExternal else { return }
                    self.lastScreenshotChangeCount = currentChangeCount
                    self.screenshotState = .capturing
                    defer { self.endScreenshotCapture(request: request) }
                    await self.uploadImagePayload(payload, isScreenshot: true, using: selection, model: model)
                    self.revealPendingInteraction()
                    return
                }
                if capabilities.hasFileURL, pasteboard.changeCount == currentChangeCount {
                    let copiedImageFiles = Self.copiedImageFileURLs(from: pasteboard)
                    if !copiedImageFiles.isEmpty {
                        guard self.screenshotRequestID == request, self.screenshotState == .awaitingExternal else { return }
                        self.lastScreenshotChangeCount = currentChangeCount
                        self.screenshotState = .capturing
                        defer { self.endScreenshotCapture(request: request) }
                        await model.upload(copiedImageFiles, to: selection.destination, expectedGeneration: selection.generation)
                        self.revealPendingInteraction()
                        return
                    }
                }
            }
            if let self, self.screenshotRequestID == request, self.screenshotState == .awaitingExternal {
                self.endScreenshotCapture(request: request)
            }
        }
    }

    private static let cachedImagePasteboardTypes: Set<NSPasteboard.PasteboardType> = {
        var types = Set(NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) })
        types.insert(.png)
        types.insert(.tiff)
        return types
    }()

    private static func pasteboardCapabilities(for pasteboard: NSPasteboard) -> (hasImage: Bool, hasFileURL: Bool) {
        guard let types = pasteboard.types, !types.isEmpty else { return (false, false) }
        var hasImage = false
        var hasFileURL = false
        for type in types {
            if type == .fileURL {
                hasFileURL = true
            } else if !hasImage,
                      cachedImagePasteboardTypes.contains(type)
                        || UTType(type.rawValue)?.conforms(to: .image) == true {
                hasImage = true
            }
            if hasImage && hasFileURL { break }
        }
        return (hasImage, hasFileURL)
    }

    private static func copiedImageFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else { return [] }
        return urls.filter { url in
            guard url.isFileURL,
                  let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .image)
        }
    }

    private func handleScreenshotCallback(_ callback: MacScreenshotCallback) {
        let pendingRequest = screenshotRequestID
        let pendingSelection = screenshotSelection
        switch callback {
        case .acceptSnip:
            // Claim this clipboard revision before starting asynchronous work.
            // A delayed callback must not cancel a watcher-owned upload.
            let count = NSPasteboard.general.changeCount
            guard count != lastScreenshotChangeCount,
                  screenshotState == .idle || screenshotState == .awaitingExternal else { return }
            if let pendingRequest { endScreenshotCapture(request: pendingRequest) }
            guard let model = AppEnvironment.model else { showMainWindow(); return }
            lastScreenshotChangeCount = count
            Task { @MainActor in
                await model.prepareAutomaticSync()
                guard NSPasteboard.general.changeCount == count,
                      let selection = pendingSelection ?? readyUploadSelection(in: model),
                      selection.generation == model.snapshotGeneration else { return }
                do {
                    if let payload = try await ClipboardImagePayload.readMac(from: .general) {
                        await uploadImagePayload(payload, isScreenshot: true, using: selection, model: model)
                    } else {
                        guard NSPasteboard.general.changeCount == count else { return }
                        let imageFiles = Self.copiedImageFileURLs(from: .general)
                        if !imageFiles.isEmpty {
                            await model.upload(imageFiles, to: selection.destination, expectedGeneration: selection.generation)
                        } else {
                            model.error = L10n.tr("剪贴板中没有可上传的截图。")
                        }
                    }
                } catch {
                    model.error = error.localizedDescription
                }
                revealPendingInteraction()
            }
        case .snipError(_, let message):
            if let pendingRequest { endScreenshotCapture(request: pendingRequest) }
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty, trimmed.lowercased() != "cancel", trimmed.lowercased() != "cancelled" {
                AppEnvironment.model?.error = trimmed
                revealPendingInteraction()
            }
        }
    }

    private nonisolated static func writeCapturedPNG(_ image: CGImage, to directory: URL, filename: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(filename)
            guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw MacInteractionError.imageWriteFailed
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw MacInteractionError.imageWriteFailed }
            return file
        }.value
    }

    private nonisolated static func writeImageData(_ data: Data, to directory: URL, filename: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(filename)
            try data.write(to: file, options: .atomic)
            return file
        }.value
    }

    private func uploadCapturedImage(_ image: CGImage, using selection: UploadSelection, model: AppModel) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("upic-capture-\(UUID().uuidString)", isDirectory: true)
        defer {
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
        }
        let filename = L10n.tr("截图-\(AppModel.captureTimestampTag()).png")
        let file = try await Self.writeCapturedPNG(image, to: directory, filename: filename)
        await model.upload([file], to: selection.destination, expectedGeneration: selection.generation)
    }

    private func uploadImagePayload(_ payload: ClipboardImagePayload, isScreenshot: Bool,
                                    using selection: UploadSelection, model: AppModel) async {
        let timestamp = AppModel.captureTimestampTag()
        let filename = isScreenshot
            ? L10n.tr("截图-\(timestamp).\(payload.fileExtension)")
            : L10n.tr("图片-\(timestamp).\(payload.fileExtension)")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("upic-capture-\(UUID().uuidString)", isDirectory: true)
        defer {
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
        }
        do {
            let file = try await Self.writeImageData(payload.data, to: directory, filename: filename)
            await model.upload([file], to: selection.destination, expectedGeneration: selection.generation)
        } catch {
            model.error = error.localizedDescription
        }
    }

    private func observeScreenshotPreparationAccount(_ model: AppModel, request: UUID) {
        withObservationTracking {
            _ = model.snapshotGeneration
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model, self.screenshotRequestID == request,
                      self.screenshotState == .authorizing || self.screenshotState == .awaitingExternal else { return }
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
        externalScreenshotWatchTask?.cancel(); externalScreenshotWatchTask = nil
        let session = areaSelectionSession
        areaSelectionSession = nil
        session?.cancel()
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
                let configuration = SCScreenshotConfiguration()
                let width = (filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded(.up)
                let height = (filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded(.up)
                guard width.isFinite, height.isFinite, width > 0, height > 0,
                      width < CGFloat(Int.max), height < CGFloat(Int.max) else { throw MacInteractionError.invalidCapture }
                configuration.width = Int(width)
                configuration.height = Int(height)
                configuration.showsCursor = false
                configuration.dynamicRange = .sdr
                let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration)
                guard let image = output.sdrImage else { throw MacInteractionError.invalidCapture }
                if let model = AppEnvironment.model {
                    try await self.uploadCapturedImage(image, using: selection, model: model)
                }
            } catch is CancellationError {
                return
            } catch {
                AppEnvironment.model?.error = error.localizedDescription
            }
            self.revealPendingInteraction()
        }
    }
}

/// Decides whether an AppKit `applicationShouldHandleReopen` callback came from
/// an explicit user action (Finder, Spotlight, Dock, `open -a`) or a silent
/// background wake (Shortcuts `BackgroundShortcutRunner`, Finder/Share receipts,
/// or `open -g`).
enum MacReopenPolicy {
    static func shouldShowMainWindow(
        hasPendingFinderReceipt: Bool,
        hasPendingShareNotification: Bool,
        isApplicationActive: Bool,
        reopenAppleEvent: NSAppleEventDescriptor?
    ) -> Bool {
        if hasPendingFinderReceipt || hasPendingShareNotification {
            return false
        }
        if let event = reopenAppleEvent,
           event.eventClass == AEEventClass(kCoreEventClass),
           event.eventID == AEEventID(kAEReopenApplication) {
            let activationExpected = event
                .paramDescriptor(forKeyword: AEKeyword(kAEApplicationActivationExpected))?
                .booleanValue
            if activationExpected == false {
                return false
            }
            if activationExpected == nil && !isApplicationActive {
                return false
            }
        }
        return true
    }
}

/// Safe, App Sandbox-compliant public `upic://` automation routes.
/// Public URLs never accept local file paths (`file://` or filesystem paths);
/// Finder uploads continue to require single-use private App Group receipts.
enum MacPublicURLRoute: Equatable, Sendable {
    case uploadClipboard
    case screenshot
    case uploadURL(URL, targetName: String?)

    static let maximumIncomingURLBytes = 4_096
    static let maximumRemoteURLBytes = 2_048
    static let maximumTargetNameBytes = 256

    static func parse(_ url: URL) -> Self? {
        guard url.absoluteString.utf8.count <= maximumIncomingURLBytes,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "upic",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let host = components.host?.lowercased() else {
            return nil
        }

        let items = components.queryItems ?? []
        switch host {
        case "upload-clipboard":
            guard items.isEmpty else { return nil }
            return .uploadClipboard
        case "screenshot":
            guard items.isEmpty else { return nil }
            return .screenshot
        case "upload-url":
            var rawURL: String?
            var rawTarget: String?
            for item in items {
                switch item.name.lowercased() {
                case "url":
                    guard rawURL == nil, let value = item.value else { return nil }
                    rawURL = value
                case "target":
                    guard rawTarget == nil else { return nil }
                    rawTarget = item.value
                default:
                    // Reject unknown parameters (such as file/path) strictly.
                    return nil
                }
            }
            guard let rawURL, let remoteURL = parseRemoteHTTPURL(rawURL) else { return nil }
            let targetName: String?
            if let rawTarget {
                guard !containsControlCharacters(rawTarget) else { return nil }
                let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.utf8.count <= maximumTargetNameBytes else { return nil }
                targetName = trimmed.isEmpty ? nil : trimmed
            } else {
                targetName = nil
            }
            return .uploadURL(remoteURL, targetName: targetName)
        default:
            return nil
        }
    }

    private static func parseRemoteHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maximumRemoteURLBytes else { return nil }
        guard !containsControlCharacters(trimmed) else { return nil }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = URL(string: trimmed),
              let urlScheme = url.scheme?.lowercased(),
              urlScheme == scheme,
              let urlHost = url.host, !urlHost.isEmpty,
              url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }

    private static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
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
