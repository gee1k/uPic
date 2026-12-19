import UPicLocalization
import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import UPicUI
import UPicDomain
import Observation

@main struct UPicMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var statusMenu: MacStatusMenuController?
    @State private var shortcuts = MacKeyboardShortcuts.shared
    @State private var screenshotPrefs = MacScreenshotPreferences.shared
    private var libraryReady: Bool { AppEnvironment.model?.snapshotGeneration != nil }
    private var uploadReady: Bool { AppEnvironment.model?.canUploadToSelectedDestination == true }
    var body: some Scene {
        Window("uPic", id: "main") {
            MacMainContent(delegate: delegate)
                .handlesExternalEvents(preferring: [], allowing: [])
        }.defaultSize(width: 880, height: 580)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Resolve the action while SwiftUI has installed this environment.
            // A later AppKit callback must retain the action itself, rather than
            // read an App value's Environment property outside that update.
            let windowAction = openWindow
            delegate.installMainWindowAction { windowAction(id: "main") }
            if statusMenu == nil { statusMenu = MacStatusMenuController(delegate: delegate) }
            if phase == .active { Task { await AppEnvironment.model?.prepareAutomaticSync() } }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(L10n.tr("设置…")) {
                    AppEnvironment.model?.showSettings = true
                    delegate.showMainWindow()
                }.keyboardShortcut(",").disabled(AppEnvironment.model == nil)
            }
            CommandGroup(after: .textEditing) {
                Button(L10n.tr("搜索历史")) {
                    AppEnvironment.model?.showHistorySearch = true
                    delegate.showMainWindow()
                }.keyboardShortcut("f").disabled(!libraryReady)
            }
            CommandGroup(replacing: .singleWindowList) {
                // The default list removes a closed Window. Keep an explicit
                // command so a menu-bar-only process can always reopen it.
                Button("uPic") { delegate.showMainWindow() }
            }
            CommandGroup(after: .newItem) {
                Button(L10n.tr("上传文件…")) { delegate.chooseFiles() }.keyboardShortcut("o").disabled(!uploadReady)
                Button(L10n.tr("从网址上传…")) { delegate.uploadFromURL() }
                    .disabled(!uploadReady || AppEnvironment.model?.isDownloadingRemoteURL == true)
                Button(L10n.tr("粘贴并上传")) { delegate.pasteAndUpload() }
                    .keyboardShortcut(shortcuts.swiftUIShortcut(for: .paste))
                    .disabled(!uploadReady)
                Button(screenshotPrefs.tool.menuItemTitle) { delegate.captureScreenshot() }
                    .keyboardShortcut(shortcuts.swiftUIShortcut(for: .screenshot))
                    .disabled(!uploadReady)
            }
        }

    }
}

/// AppKit owns menu layout, keyboard navigation, checkmarks, and highlighting.
/// SwiftUI's Label does not expose macOS 27's explicit menu-image visibility.
@MainActor private final class MacStatusMenuController: NSObject, NSMenuDelegate {
    private struct ThumbnailCacheKey: Hashable {
        let generation: UUID
        let recordID: UUID
        let thumbnailName: String
        let updatedAt: Date
    }

    private enum FeedbackTimerMode: Equatable {
        case none
        case indeterminateSpinner
        case completionExpiration(Date)
    }

    private struct ButtonRenderState: Equatable {
        let isDragHighlighted: Bool
        let phase: UploadStatusSummary.Phase
        let isActive: Bool
        let progress: Double?
        let percentage: Int?
        let title: String
    }

    private let statusItem: NSStatusItem
    private weak var appDelegate: MacAppDelegate?
    private var progressItem: NSMenuItem?
    private var progressSeparator: NSMenuItem?
    private var dropOverlay: MacStatusItemDropOverlayView?
    private var isDragHighlighted = false
    private var tracker = UploadStatusTracker()
    private var summary = UploadStatusSummary()
    private var feedbackTimer: Timer?
    private var feedbackTimerMode: FeedbackTimerMode = .none
    private var completionBannerDeadline: Date?
    private var lastObservedGeneration: UUID?
    private var lastObservedJobAttempts: [UUID: UUID] = [:]
    private var lastRenderedButtonState: ButtonRenderState?
    private var cachedDeterminateProgress: Double?
    private var cachedDeterminateImage: NSImage?
    private let idleStatusImage: NSImage = MacUploadGlyph.image(size: 19)
    private let menuGlyphImage: NSImage = MacUploadGlyph.image(size: 16)
    private let activeRingGlyphImage: NSImage = MacUploadGlyph.image(size: 12)
    private lazy var dragHighlightImage: NSImage = MacMenuImages.symbol("arrow.up.circle.fill") ?? idleStatusImage
    private lazy var succeededStatusImage: NSImage = MacMenuImages.symbol("checkmark.circle") ?? idleStatusImage
    private lazy var failedStatusImage: NSImage = MacMenuImages.symbol("exclamationmark.circle") ?? idleStatusImage
    private lazy var cancelledStatusImage: NSImage = MacMenuImages.symbol("xmark.circle") ?? idleStatusImage
    private var thumbnailCache: [ThumbnailCacheKey: NSImage] = [:]
    private var thumbnailCacheGeneration: UUID?
    private var lastPrewarmedKeys: [ThumbnailCacheKey] = []
    private var pendingThumbnailTasks: [ThumbnailCacheKey: Task<Void, Never>] = [:]
    private var activeRecentMenuItems: [ThumbnailCacheKey: [NSMenuItem]] = [:]

    init(delegate: MacAppDelegate) {
        appDelegate = delegate
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if let button = statusItem.button {
            button.image = idleStatusImage
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            button.imagePosition = .imageOnly
            button.toolTip = "uPic"
            button.setAccessibilityLabel("uPic")
            button.setAccessibilityIdentifier("upic.status")
            let overlay = MacStatusItemDropOverlayView(
                frame: button.bounds,
                onHighlightChanged: { [weak self] highlighted in
                    self?.setDragHighlighted(highlighted)
                },
                onDropFiles: { [weak self] urls in
                    self?.appDelegate?.handleExternalFiles(urls)
                },
                onDropImageSnapshot: { [weak self] snapshot in
                    self?.appDelegate?.uploadDroppedImageSnapshot(snapshot)
                }
            )
            overlay.autoresizingMask = [.width, .height]
            overlay.toolTip = button.toolTip
            button.addSubview(overlay)
            dropOverlay = overlay
        }
        let menu = NSMenu(title: "uPic")
        menu.autoenablesItems = false
        menu.showsStateColumn = false
        menu.delegate = self
        statusItem.menu = menu
        rebuild(menu)
        observeModel()
    }

    private func setDragHighlighted(_ highlighted: Bool) {
        guard isDragHighlighted != highlighted else { return }
        isDragHighlighted = highlighted
        lastRenderedButtonState = nil
        if let button = statusItem.button {
            button.highlight(highlighted)
            button.image = highlighted ? dragHighlightImage : statusImage()
        }
    }

    /// Observe the app's existing queue snapshots; this never starts a second
    /// upload engine, queries the database, or depends on an open main window.
    private func observeModel() {
        withObservationTracking {
            _ = AppEnvironment.model?.snapshotGeneration
            _ = AppEnvironment.model?.jobs
            _ = AppEnvironment.model?.records
            refreshProgress()
            prewarmRecentThumbnails()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeModel() }
        }
    }

    private func resetThumbnailCache(for generation: UUID?) {
        thumbnailCacheGeneration = generation
        lastPrewarmedKeys.removeAll()
        for task in pendingThumbnailTasks.values { task.cancel() }
        pendingThumbnailTasks.removeAll()
        thumbnailCache.removeAll()
        activeRecentMenuItems.removeAll()
    }

    private func thumbnailCacheKey(for record: UploadRecord, generation: UUID) -> ThumbnailCacheKey? {
        guard record.thumbnailPurgedAt == nil, let name = record.thumbnailName else { return nil }
        return ThumbnailCacheKey(
            generation: generation,
            recordID: record.id,
            thumbnailName: name,
            updatedAt: record.updatedAt
        )
    }

    /// Preloads local-only thumbnails for the most recent uploads so opening the
    /// status menu displays crisp 28×28 @2x previews immediately without network I/O.
    private func prewarmRecentThumbnails() {
        guard let model = AppEnvironment.model, let generation = model.snapshotGeneration else {
            if thumbnailCacheGeneration != nil || !thumbnailCache.isEmpty || !pendingThumbnailTasks.isEmpty {
                resetThumbnailCache(for: nil)
            }
            return
        }
        if thumbnailCacheGeneration != generation {
            resetThumbnailCache(for: generation)
        }
        let recentRecords = Array(model.records.prefix(MacRecentUploadMenuSupport.recentLimit))
        let desiredEntries: [(record: UploadRecord, key: ThumbnailCacheKey)] = recentRecords.compactMap { record in
            guard let key = thumbnailCacheKey(for: record, generation: generation) else { return nil }
            return (record, key)
        }
        let desiredKeys = desiredEntries.map(\.key)
        guard desiredKeys != lastPrewarmedKeys else { return }
        lastPrewarmedKeys = desiredKeys

        let validKeys = Set(desiredKeys)
        for entry in desiredEntries {
            loadThumbnailIfNeeded(for: entry.record, key: entry.key, model: model)
        }
        thumbnailCache = thumbnailCache.filter { validKeys.contains($0.key) }
        for (key, task) in pendingThumbnailTasks where !validKeys.contains(key) {
            task.cancel()
            pendingThumbnailTasks.removeValue(forKey: key)
        }
    }

    private func resolveCachedThumbnail(for key: ThumbnailCacheKey?) -> NSImage? {
        guard let key else { return nil }
        return thumbnailCache[key]
    }

    private func loadThumbnailIfNeeded(for record: UploadRecord, key: ThumbnailCacheKey, model: AppModel) {
        guard thumbnailCache[key] == nil, pendingThumbnailTasks[key] == nil else { return }
        pendingThumbnailTasks[key] = Task { @MainActor [weak self] in
            defer { self?.pendingThumbnailTasks.removeValue(forKey: key) }
            guard let data = try? await model.store.thumbnailData(for: record, expectedGeneration: key.generation),
                  !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .utility) {
                MacRecentUploadMenuSupport.renderThumbnailCGImage(from: data)
            }.value
            guard !Task.isCancelled, let self,
                  self.thumbnailCacheGeneration == key.generation,
                  AppEnvironment.model?.snapshotGeneration == key.generation,
                  let cgImage = rendered?.cgImage else { return }
            let image = MacRecentUploadMenuSupport.makeNSImage(from: cgImage)
            self.thumbnailCache[key] = image
            if let items = self.activeRecentMenuItems[key] {
                for menuItem in items {
                    menuItem.image = image
                }
            }
        }
    }

    private func refreshProgress(fromTimer: Bool = false) {
        let model = AppEnvironment.model
        let jobs = model?.jobs ?? []
        let generation = model?.snapshotGeneration
        let now = Date.now

        let currentAttempts = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.executionAttemptID) })
        let hasNewAttempt = generation == lastObservedGeneration
            && currentAttempts.contains { id, attempt in lastObservedJobAttempts[id] != attempt }
        let generationChanged = generation != lastObservedGeneration
        lastObservedGeneration = generation
        lastObservedJobAttempts = currentAttempts

        let previousSummary = summary
        summary = tracker.observe(jobs: jobs, generation: generation, now: now)
        let idle = summary.phase == .idle
        if idle {
            cachedDeterminateProgress = nil
            cachedDeterminateImage = nil
        }

        let renderState = ButtonRenderState(
            isDragHighlighted: isDragHighlighted,
            phase: summary.phase,
            isActive: summary.isActive,
            progress: summary.progress,
            percentage: summary.percentage,
            title: summary.title
        )
        let needsSpinnerFrame = summary.isActive && summary.progress == nil && !isDragHighlighted
        if renderState != lastRenderedButtonState || (fromTimer && needsSpinnerFrame) {
            lastRenderedButtonState = renderState
            updateStatusButton()
        }

        if progressItem?.title != summary.title {
            progressItem?.title = summary.title
        }
        if progressItem?.isHidden != idle {
            progressItem?.isHidden = idle
        }
        if progressSeparator?.isHidden != idle {
            progressSeparator?.isHidden = idle
        }

        updateFeedbackTimer(
            now: now,
            previousSummary: previousSummary,
            hasNewAttempt: hasNewAttempt,
            generationChanged: generationChanged
        )
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        button.image = isDragHighlighted ? dragHighlightImage : statusImage()
        let titleText = summary.isActive ? (summary.percentage.map { "\($0)%" } ?? "") : ""
        if button.title != titleText {
            button.title = titleText
        }
        let imagePosition: NSControl.ImagePosition = titleText.isEmpty ? .imageOnly : .imageLeading
        if button.imagePosition != imagePosition {
            button.imagePosition = imagePosition
        }
        if button.toolTip != summary.title {
            button.toolTip = summary.title
            dropOverlay?.toolTip = summary.title
            button.setAccessibilityValue(summary.title)
        }
        let targetLength = titleText.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
        if statusItem.length != targetLength {
            statusItem.length = targetLength
        }
    }

    private func invalidateFeedbackTimer() {
        feedbackTimer?.invalidate()
        feedbackTimer = nil
        feedbackTimerMode = .none
    }

    private func updateFeedbackTimer(
        now: Date,
        previousSummary: UploadStatusSummary,
        hasNewAttempt: Bool,
        generationChanged: Bool
    ) {
        if summary.phase == .idle {
            completionBannerDeadline = nil
            invalidateFeedbackTimer()
            return
        }

        if summary.isActive {
            completionBannerDeadline = nil
            if summary.progress == nil {
                // Common modes keep the indeterminate spinner moving while AppKit tracks the menu.
                if feedbackTimerMode != .indeterminateSpinner {
                    invalidateFeedbackTimer()
                    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
                        guard let self else { timer.invalidate(); return }
                        MainActor.assumeIsolated { self.refreshProgress(fromTimer: true) }
                    }
                    feedbackTimer = timer
                    feedbackTimerMode = .indeterminateSpinner
                    RunLoop.main.add(timer, forMode: .common)
                }
            } else {
                // Determinate progress redraws only on real observation updates.
                invalidateFeedbackTimer()
            }
            return
        }

        // Schedule a single one-shot timer at the 6-second post-completion expiration instant.
        let enteredNewTerminalBanner = generationChanged
            || completionBannerDeadline == nil
            || previousSummary.isActive
            || previousSummary.phase == .idle
            || hasNewAttempt
        if enteredNewTerminalBanner {
            completionBannerDeadline = now.addingTimeInterval(6.05)
        }
        let targetDate = completionBannerDeadline ?? now.addingTimeInterval(6.05)
        if feedbackTimerMode != .completionExpiration(targetDate) || feedbackTimer == nil {
            invalidateFeedbackTimer()
            let delay = max(0.05, targetDate.timeIntervalSince(now))
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.feedbackTimer = nil
                    self.feedbackTimerMode = .none
                    self.refreshProgress(fromTimer: true)
                }
            }
            feedbackTimer = timer
            feedbackTimerMode = .completionExpiration(targetDate)
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func statusImage() -> NSImage {
        guard summary.isActive else {
            switch summary.phase {
            case .succeeded: return succeededStatusImage
            case .failed, .uncertain: return failedStatusImage
            case .cancelled: return cancelledStatusImage
            default: return idleStatusImage
            }
        }
        let progress = summary.progress
        if let progress, cachedDeterminateProgress == progress, let cached = cachedDeterminateImage {
            return cached
        }
        let glyph = activeRingGlyphImage
        let rotation = progress == nil
            ? Date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8 * 2 * Double.pi
            : 0
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setLineWidth(1.4)
            context.setLineCap(.round)
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.22).cgColor)
            context.strokeEllipse(in: CGRect(x: 1, y: 1, width: 18, height: 18))
            let start = Double.pi / 2 - rotation
            let length = (progress ?? 0.24) * 2 * Double.pi
            if length > 0 {
                context.setStrokeColor(NSColor.black.cgColor)
                context.addArc(center: CGPoint(x: 10, y: 10), radius: 9,
                               startAngle: start, endAngle: start - length, clockwise: true)
                context.strokePath()
            }
            glyph.draw(in: CGRect(x: 4, y: 4, width: 12, height: 12))
            return true
        }
        image.isTemplate = true
        if let progress {
            cachedDeterminateProgress = progress
            cachedDeterminateImage = image
        }
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        rebuild(menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        activeRecentMenuItems.removeAll()
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        let progress = item(summary.title, symbol: "arrow.up.circle") { [weak self] in
            AppEnvironment.model?.showUploadTasks = true
            self?.appDelegate?.showMainWindow()
        }
        progress.image = menuGlyphImage
        progress.isHidden = summary.phase == .idle
        progress.toolTip = L10n.tr("查看上传任务")
        progressItem = progress
        menu.addItem(progress)
        let separator = NSMenuItem.separator()
        separator.isHidden = progress.isHidden
        progressSeparator = separator
        menu.addItem(separator)
        let model = AppEnvironment.model
        let libraryReady = model?.snapshotGeneration != nil
        let uploadReady = model?.canUploadToSelectedDestination == true
        if !libraryReady {
            menu.addItem(placeholder(model == nil ? L10n.tr("无法打开资料库") : L10n.tr("正在准备资料库…"), symbol: "externaldrive"))
            menu.addItem(.separator())
        }
        let files = item(L10n.tr("选择文件…"), symbol: "folder", key: "o") { [weak self] in self?.appDelegate?.chooseFiles() }
        files.isEnabled = uploadReady
        menu.addItem(files)
        let fromURL = item(L10n.tr("从网址上传…"), symbol: "link.badge.plus") { [weak self] in
            self?.appDelegate?.uploadFromURL()
        }
        fromURL.isEnabled = uploadReady && model?.isDownloadingRemoteURL == false
        menu.addItem(fromURL)
        let paste = item(L10n.tr("粘贴并上传"), symbol: "doc.on.clipboard") { [weak self] in self?.appDelegate?.pasteAndUpload() }
        MacKeyboardShortcuts.shared.apply(to: paste, for: .paste)
        paste.isEnabled = uploadReady
        menu.addItem(paste)
        let screenshot = item(MacScreenshotPreferences.shared.tool.menuItemTitle, symbol: "camera.viewfinder") { [weak self] in
            self?.appDelegate?.captureScreenshot()
        }
        MacKeyboardShortcuts.shared.apply(to: screenshot, for: .screenshot)
        screenshot.isEnabled = uploadReady
        menu.addItem(screenshot)
        menu.addItem(.separator())

        if let model {
            let generation = model.snapshotGeneration
            let destinations = NSMenu(title: L10n.tr("上传目标"))
            destinations.autoenablesItems = false
            for destination in model.destinations {
                let choice = item(destination.name, symbol: "externaldrive") { [weak model] in
                    guard let model, generation == model.snapshotGeneration,
                          model.destinations.contains(where: { $0.id == destination.id }) else { return }
                    model.selectedDestinationID = destination.id
                }
                let state = model.configurationState(for: destination)
                choice.subtitle = state.label
                choice.image = state == .ready ? destinationImage(destination, model: model) : MacMenuImages.symbol("exclamationmark.triangle")
                if state != .ready { choice.toolTip = state.uploadIssue }
                choice.state = destination.id == model.selectedDestinationID ? .on : .off
                choice.isEnabled = libraryReady
                destinations.addItem(choice)
            }
            if destinations.items.isEmpty {
                destinations.addItem(placeholder(L10n.tr("尚未添加上传目标"), symbol: "externaldrive"))
            }
            let destinationItem = item(L10n.tr("上传到：\(model.selectedDestination?.name ?? L10n.tr("未选择"))"), symbol: "externaldrive")
            if let destination = model.selectedDestination {
                let state = model.configurationState(for: destination)
                destinationItem.image = state == .ready ? destinationImage(destination, model: model) : MacMenuImages.symbol("exclamationmark.triangle")
                if state != .ready { destinationItem.subtitle = state.label }
            }
            destinationItem.submenu = destinations
            destinationItem.isEnabled = libraryReady
            menu.addItem(destinationItem)

            let formats = NSMenu(title: L10n.tr("链接格式"))
            formats.autoenablesItems = false
            for format in OutputFormat.allCases {
                let choice = item(format.label, symbol: formatSymbol(format)) { [weak model] in
                    guard let model, let generation, generation == model.snapshotGeneration else { return }
                    Task { await model.updatePreferences(changes: [.outputFormat(format)], expectedGeneration: generation) }
                }
                choice.state = format == model.preferences.outputFormat ? .on : .off
                choice.isEnabled = libraryReady
                formats.addItem(choice)
            }
            let formatItem = item(L10n.tr("链接格式：\(model.preferences.outputFormat.label)"), symbol: "link")
            formatItem.submenu = formats
            formatItem.isEnabled = libraryReady
            menu.addItem(formatItem)

            let recent = NSMenu(title: L10n.tr("最近上传"))
            recent.autoenablesItems = false
            recent.showsStateColumn = false
            activeRecentMenuItems.removeAll()
            let currentFormat = model.preferences.outputFormat
            let alternateFormat = MacRecentUploadMenuSupport.alternateFormat(for: currentFormat)
            let now = Date.now
            for record in model.records.prefix(MacRecentUploadMenuSupport.recentLimit) {
                let key = generation.flatMap { thumbnailCacheKey(for: record, generation: $0) }
                let resolvedThumbnail = resolveCachedThumbnail(for: key)
                let itemImage = resolvedThumbnail ?? MacRecentUploadMenuSupport.placeholderImage(for: record)
                let title = MacRecentUploadMenuSupport.displayFilename(record.filename)
                let relativeTime = MacRecentUploadMenuSupport.relativeTimeString(for: record.createdAt, relativeTo: now)
                let primarySubtitle = MacRecentUploadMenuSupport.primarySubtitle(
                    destinationName: record.destinationName,
                    relativeTime: relativeTime
                )
                let primaryTooltip = MacRecentUploadMenuSupport.primaryTooltip(
                    filename: record.filename,
                    displayFilename: title,
                    destinationName: record.destinationName,
                    relativeTime: relativeTime,
                    currentFormat: currentFormat,
                    alternateFormat: alternateFormat
                )
                let recordItem = recentMenuItem(
                    title: title,
                    subtitle: primarySubtitle,
                    toolTip: primaryTooltip,
                    image: itemImage,
                    isAlternate: false,
                    enabled: libraryReady
                ) { [weak self, weak model] in
                    guard let model, generation == model.snapshotGeneration,
                          let current = model.recordsByID[record.id] else { return }
                    let activeFormat = model.preferences.outputFormat
                    let chosenFormat = NSEvent.modifierFlags.contains(.option)
                        ? MacRecentUploadMenuSupport.alternateFormat(for: activeFormat)
                        : activeFormat
                    if !model.copy(model.output(for: current, format: chosenFormat)) {
                        self?.appDelegate?.revealPendingInteraction()
                    }
                }
                recent.addItem(recordItem)

                let alternateSubtitle = MacRecentUploadMenuSupport.alternateSubtitle(
                    alternateFormat: alternateFormat,
                    destinationName: record.destinationName
                )
                let alternateTooltip = MacRecentUploadMenuSupport.alternateTooltip(
                    filename: record.filename,
                    displayFilename: title,
                    alternateFormat: alternateFormat
                )
                let alternateItem = recentMenuItem(
                    title: title,
                    subtitle: alternateSubtitle,
                    toolTip: alternateTooltip,
                    image: itemImage,
                    isAlternate: true,
                    enabled: libraryReady
                ) { [weak self, weak model] in
                    guard let model, generation == model.snapshotGeneration,
                          let current = model.recordsByID[record.id] else { return }
                    let activeFormat = model.preferences.outputFormat
                    let altFormat = MacRecentUploadMenuSupport.alternateFormat(for: activeFormat)
                    if !model.copy(model.output(for: current, format: altFormat)) {
                        self?.appDelegate?.revealPendingInteraction()
                    }
                }
                recent.addItem(alternateItem)

                if resolvedThumbnail == nil, let key {
                    activeRecentMenuItems[key] = [recordItem, alternateItem]
                    loadThumbnailIfNeeded(for: record, key: key, model: model)
                }
            }
            if recent.items.isEmpty { recent.addItem(placeholder(L10n.tr("还没有上传记录"), symbol: "clock")) }
            let recentItem = item(L10n.tr("最近上传"), symbol: "clock")
            recentItem.submenu = recent
            recentItem.isEnabled = libraryReady
            menu.addItem(recentItem)
            menu.addItem(.separator())
        }

        let open = item(L10n.tr("打开 uPic"), symbol: "macwindow") { [weak self] in self?.appDelegate?.showMainWindow() }
        open.image = menuGlyphImage
        menu.addItem(open)
        let settings = item(L10n.tr("设置…"), symbol: "gearshape", key: ",") { [weak self] in
            AppEnvironment.model?.showSettings = true
            self?.appDelegate?.showMainWindow()
        }
        settings.isEnabled = model != nil
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("退出 uPic"), symbol: "power", key: "q") { NSApp.terminate(nil) })
    }

    private func destinationImage(_ destination: Destination, model: AppModel) -> NSImage? {
        MacMenuImages.destination(destination, pluginName: model.plugins.first { $0.manifest.id == destination.pluginID }?.localizedManifest().name)
    }

    private func formatSymbol(_ format: OutputFormat) -> String {
        switch format {
        case .url: "link"
        case .markdown: "text.document"
        case .html: "chevron.left.forwardslash.chevron.right"
        case .custom: "textformat"
        }
    }

    private func placeholder(_ title: String, symbol: String) -> NSMenuItem {
        let result = item(title, symbol: symbol)
        result.isEnabled = false
        return result
    }

    private func recentMenuItem(
        title: String,
        subtitle: String,
        toolTip: String,
        image: NSImage,
        isAlternate: Bool,
        enabled: Bool,
        action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let result = StatusActionMenuItem(title: title, action: action)
        result.subtitle = subtitle
        result.toolTip = toolTip
        result.image = image
        result.keyEquivalent = ""
        result.keyEquivalentModifierMask = isAlternate ? [.option] : []
        result.isAlternate = isAlternate
        result.isEnabled = enabled
        #if compiler(>=6.4)
        if #available(macOS 27, *) { result.preferredImageVisibility = .visible }
        #endif
        return result
    }

    private func item(_ title: String, symbol: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], action: (@MainActor () -> Void)? = nil) -> NSMenuItem {
        let result: NSMenuItem
        if let action { result = StatusActionMenuItem(title: title, action: action) }
        else { result = NSMenuItem(title: title, action: nil, keyEquivalent: "") }
        result.image = MacMenuImages.symbol(symbol)
        result.keyEquivalent = key
        result.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        // macOS 27 normally hides NSMenuItem.image even when it is populated.
        // This public preference retains native menu rendering on both 26 and 27.
        // https://developer.apple.com/documentation/appkit/nsmenuitem/preferredimagevisibility
        #if compiler(>=6.4)
        if #available(macOS 27, *) { result.preferredImageVisibility = .visible }
        #endif
        return result
    }
}

@MainActor private final class StatusActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void
    init(title: String, action: @escaping @MainActor () -> Void) {
        handler = action
        super.init(title: title, action: #selector(performAction), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("Status menu items are created in code.") }
    @objc private func performAction() { handler() }
}

/// Pure formatting and local-only thumbnail rendering helpers for the macOS
/// status bar's "Recent Uploads" submenu.
enum MacRecentUploadMenuSupport {
    struct RenderedThumbnail: @unchecked Sendable {
        let cgImage: CGImage
    }

    static let recentLimit = 8
    static let thumbnailPointSize: CGFloat = 28
    static let thumbnailScale: CGFloat = 2
    static let thumbnailPixelSize = Int(thumbnailPointSize * thumbnailScale)
    static let thumbnailCornerRadiusPoints: CGFloat = 6
    static let maximumThumbnailBytes = 2 * 1024 * 1024

    /// Raw URL when the active format is Markdown/HTML/Custom; Markdown when active is URL.
    static func alternateFormat(for current: OutputFormat) -> OutputFormat {
        current == .url ? .markdown : .url
    }

    static func displayFilename(_ filename: String, maxLength: Int = 44) -> String {
        guard filename.count > maxLength, maxLength >= 12 else { return filename }
        let suffixCount = min(18, maxLength / 2 - 1)
        let prefixCount = maxLength - suffixCount - 1
        return "\(filename.prefix(prefixCount))…\(filename.suffix(suffixCount))"
    }

    private final class RelativeFormatterCache: @unchecked Sendable {
        private let lock = NSLock()
        private var formatters: [String: RelativeDateTimeFormatter] = [:]

        func string(for date: Date, relativeTo now: Date, locale: Locale) -> String {
            let key = locale.identifier
            lock.lock()
            defer { lock.unlock() }
            let formatter: RelativeDateTimeFormatter
            if let cached = formatters[key] {
                formatter = cached
            } else {
                let created = RelativeDateTimeFormatter()
                created.locale = locale
                created.unitsStyle = .short
                created.dateTimeStyle = .named
                if formatters.count >= 16 {
                    formatters.removeAll(keepingCapacity: true)
                }
                formatters[key] = created
                formatter = created
            }
            return formatter.localizedString(for: min(date, now), relativeTo: now)
        }
    }

    private static let relativeFormatterCache = RelativeFormatterCache()

    static func relativeTimeString(for date: Date, relativeTo now: Date = .now, locale: Locale = .autoupdatingCurrent) -> String {
        relativeFormatterCache.string(for: date, relativeTo: now, locale: locale)
    }

    static func primarySubtitle(destinationName: String, relativeTime: String) -> String {
        L10n.tr("\(destinationName) · \(relativeTime)")
    }

    static func alternateSubtitle(alternateFormat: OutputFormat, destinationName: String) -> String {
        let copyAction = L10n.tr("复制 \(alternateFormat.label)")
        return L10n.tr("\(copyAction) · \(destinationName)")
    }

    static func primaryTooltip(
        filename: String,
        displayFilename: String,
        destinationName: String,
        relativeTime: String,
        currentFormat: OutputFormat,
        alternateFormat: OutputFormat
    ) -> String {
        let meta = primarySubtitle(destinationName: destinationName, relativeTime: relativeTime)
        let copyNow = L10n.tr("复制 \(currentFormat.label)")
        let copyAlt = L10n.tr("按住 ⌥ 复制 \(alternateFormat.label)")
        let hint = L10n.tr("\(copyNow) · \(copyAlt)")
        if filename != displayFilename {
            return "\(filename)\n\(meta)\n\(hint)"
        }
        return "\(meta)\n\(hint)"
    }

    static func alternateTooltip(
        filename: String,
        displayFilename: String,
        alternateFormat: OutputFormat
    ) -> String {
        let action = L10n.tr("复制 \(alternateFormat.label)")
        return filename != displayFilename ? "\(filename)\n\(action)" : action
    }

    /// Renders a crisp 56×56 px (`28×28` pt @2x) center-cropped rounded thumbnail
    /// from local cached bytes without touching the network or MainActor.
    static func renderThumbnailCGImage(from data: Data) -> RenderedThumbnail? {
        guard !data.isEmpty, data.count <= maximumThumbnailBytes else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              let typeIdentifier = CGImageSourceGetType(source) as String?,
              UTType(typeIdentifier)?.conforms(to: .image) == true,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
              width > 0, height > 0, width <= 30_000, height <= 30_000,
              width <= 100_000_000 / height else {
            return nil
        }

        let aspect = max(Double(width) / Double(height), Double(height) / Double(width))
        let maxDecodePixels = min(512, max(thumbnailPixelSize, Int(ceil(Double(thumbnailPixelSize) * aspect))))
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDecodePixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
              decoded.width > 0, decoded.height > 0 else {
            return nil
        }

        let pixelExtent = CGFloat(thumbnailPixelSize)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: thumbnailPixelSize,
            height: thumbnailPixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .high
        let bounds = CGRect(x: 0, y: 0, width: pixelExtent, height: pixelExtent)
        let cornerRadius = thumbnailCornerRadiusPoints * thumbnailScale
        let clipPath = CGPath(
            roundedRect: bounds,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        context.saveGState()
        context.addPath(clipPath)
        context.clip()
        let sourceWidth = CGFloat(decoded.width)
        let sourceHeight = CGFloat(decoded.height)
        let scale = max(pixelExtent / sourceWidth, pixelExtent / sourceHeight)
        let drawWidth = sourceWidth * scale
        let drawHeight = sourceHeight * scale
        let drawRect = CGRect(
            x: (pixelExtent - drawWidth) / 2,
            y: (pixelExtent - drawHeight) / 2,
            width: drawWidth,
            height: drawHeight
        )
        context.draw(decoded, in: drawRect)
        context.restoreGState()

        let borderRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let borderRadius = max(1, cornerRadius - 0.5)
        let borderPath = CGPath(
            roundedRect: borderRect,
            cornerWidth: borderRadius,
            cornerHeight: borderRadius,
            transform: nil
        )
        context.setStrokeColor(CGColor(gray: 0.5, alpha: 0.28))
        context.setLineWidth(1.0)
        context.addPath(borderPath)
        context.strokePath()

        guard let output = context.makeImage() else { return nil }
        return RenderedThumbnail(cgImage: output)
    }

    @MainActor static func makeNSImage(from cgImage: CGImage) -> NSImage {
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: thumbnailPointSize, height: thumbnailPointSize)
        )
        image.isTemplate = false
        return image
    }

    @MainActor private static var placeholderImages: [String: NSImage] = [:]

    @MainActor static func placeholderImage(for record: UploadRecord) -> NSImage {
        let symbolName = placeholderSymbolName(for: record)
        if let cached = placeholderImages[symbolName] {
            return cached
        }
        let size = NSSize(width: thumbnailPointSize, height: thumbnailPointSize)
        let image = NSImage(size: size, flipped: false) { rect in
            let badgeRect = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(
                roundedRect: badgeRect,
                xRadius: thumbnailCornerRadiusPoints,
                yRadius: thumbnailCornerRadiusPoints
            )
            NSColor.black.withAlphaComponent(0.06).setFill()
            path.fill()
            NSColor.black.withAlphaComponent(0.24).setStroke()
            path.lineWidth = 0.75
            path.stroke()

            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) {
                let symbolSize = symbol.size
                let origin = NSPoint(
                    x: (rect.width - symbolSize.width) / 2,
                    y: (rect.height - symbolSize.height) / 2
                )
                symbol.draw(in: NSRect(origin: origin, size: symbolSize))
            }
            return true
        }
        image.isTemplate = true
        placeholderImages[symbolName] = image
        return image
    }

    static func placeholderSymbolName(for record: UploadRecord) -> String {
        let mime = record.mimeType.lowercased()
        if mime.hasPrefix("image/") { return "photo" }
        if mime.hasPrefix("video/") { return "film" }
        let ext = (record.filename as NSString).pathExtension.lowercased()
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) { return "photo" }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
        }
        return "doc"
    }
}

private struct MacMainContent: View {
    @ObservedObject var delegate: MacAppDelegate
    @State private var resumeProAfterURLSheet = false
    var body: some View {
        Group {
            switch AppEnvironment.launch {
            case .success(let model):
                RootView(model: model, captureScreenshot: { delegate.captureScreenshot() })
                    .sheet(isPresented: $delegate.showingRemoteURLSheet, onDismiss: {
                        if resumeProAfterURLSheet {
                            resumeProAfterURLSheet = false
                            model.showPro = true
                        }
                    }) {
                        MacRemoteURLUploadSheet(model: model) { resumeProAfterURLSheet = true }
                    }
            case .failure(let error): LibraryStartupFailureView(error: error)
            }
        }.frame(minWidth: 760, minHeight: 480)
            .background(MainWindowReference { delegate.registerMainWindow($0) })
    }
}

/// Transparent drag-and-drop receiver layered over `NSStatusBarButton` so
/// dropping files or images onto the menu bar cloud icon uploads immediately
/// without replacing the system window delegate or interrupting menu clicks.
@MainActor private final class MacStatusItemDropOverlayView: NSView {
    private let onHighlightChanged: @MainActor (Bool) -> Void
    private let onDropFiles: @MainActor ([URL]) -> Void
    private let onDropImageSnapshot: @MainActor (ClipboardImagePayload.MacImageSnapshot) -> Void

    private static let supportedDraggedTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        .png,
        .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
        NSPasteboard.PasteboardType(UTType.webP.identifier),
        NSPasteboard.PasteboardType(UTType.image.identifier),
    ]

    init(frame: NSRect,
         onHighlightChanged: @escaping @MainActor (Bool) -> Void,
         onDropFiles: @escaping @MainActor ([URL]) -> Void,
         onDropImageSnapshot: @escaping @MainActor (ClipboardImagePayload.MacImageSnapshot) -> Void) {
        self.onHighlightChanged = onHighlightChanged
        self.onDropFiles = onDropFiles
        self.onDropImageSnapshot = onDropImageSnapshot
        super.init(frame: frame)
        registerForDraggedTypes(Self.supportedDraggedTypes)
    }

    required init?(coder: NSCoder) { fatalError("Status item drop overlay is created in code.") }

    override func isAccessibilityElement() -> Bool { false }

    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }
    override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
    override func rightMouseUp(with event: NSEvent) { superview?.rightMouseUp(with: event) }
    override func otherMouseDown(with event: NSEvent) { superview?.otherMouseDown(with: event) }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard canAccept(sender.draggingPasteboard) else { return [] }
        onHighlightChanged(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onHighlightChanged(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onHighlightChanged(false)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        canAccept(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onHighlightChanged(false)
        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty {
                onDropFiles(files)
                return true
            }
        }
        if let snapshot = ClipboardImagePayload.captureMacSnapshot(from: pasteboard) {
            onDropImageSnapshot(snapshot)
            return true
        }
        return false
    }

    private func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return true
        }
        for item in pasteboard.pasteboardItems ?? [] {
            if item.types.contains(where: { UTType($0.rawValue)?.conforms(to: .image) == true }) {
                return true
            }
        }
        return NSImage.canInit(with: pasteboard)
    }
}

/// Keep the actual primary window, rather than accidentally choosing a sheet or
/// another AppKit window when reopening from the menu bar or Dock.
private struct MainWindowReference: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> WindowObserver {
        let view = WindowObserver(); view.onWindow = onWindow; return view
    }
    func updateNSView(_ view: WindowObserver, context: Context) { view.onWindow = onWindow }
    final class WindowObserver: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
