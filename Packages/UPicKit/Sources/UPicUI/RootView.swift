import SwiftUI
import UPicLocalization
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum WorkspacePage: String, CaseIterable, Identifiable {
    case upload, history, destinations, plugins, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .upload: L10n.tr("上传")
        case .history: L10n.tr("历史")
        case .destinations: L10n.tr("上传目标")
        case .plugins: L10n.tr("插件")
        case .settings: L10n.tr("设置")
        }
    }
    var icon: String {
        switch self {
        case .upload: "arrow.up.circle"
        case .history: "clock"
        case .destinations: "externaldrive"
        case .plugins: "puzzlepiece.extension"
        case .settings: "gearshape"
        }
    }
}

enum IOSModalSheet: String, Identifiable, Equatable {
    case plugins, pro
    var id: String { rawValue }

    static func resolve(showPlugins: Bool, showPro: Bool) -> IOSModalSheet? {
        if showPlugins { return .plugins }
        if showPro { return .pro }
        return nil
    }

    @MainActor static func apply(_ selection: IOSModalSheet?, to model: AppModel) {
        switch selection {
        case .plugins:
            model.showPlugins = true
            model.showPro = false
        case .pro:
            model.showPro = true
            model.showPlugins = false
        case nil:
            if model.showPlugins {
                model.showPlugins = false
            } else {
                model.showPro = false
            }
        }
    }
}

public struct RootView: View {
    @Bindable private var model: AppModel
    private let captureScreenshot: (() -> Void)?
    @State private var page: WorkspacePage? = .upload
    #if os(macOS)
    @State private var historySearchRequest = 0
    #else
    @State private var dropCoordinator = IOSAppDropCoordinator()
    @State private var windowModalObserver = IOSWindowModalObserver()
    #endif
    public init(model: AppModel, captureScreenshot: (() -> Void)? = nil) {
        self.model = model
        self.captureScreenshot = captureScreenshot
    }

    public var body: some View {
        navigation
        #if os(macOS)
        .background(MacUploadFilePicker(model: model, requestID: model.presentedFileSelectionID).frame(width: 0, height: 0))
        .sheet(isPresented: $model.showPro) { ProView(model: model) }
        #else
        .sheet(item: activeIOSSheet) { sheet in
            switch sheet {
            case .plugins:
                PluginManagementSheet(model: model)
            case .pro:
                ProView(model: model)
            }
        }
        .fileImporter(
            isPresented: $model.showFilePicker,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true,
            onCompletion: { result in
                let selection = model.finishFileSelection()
                switch result {
                case .success(let urls):
                    guard let selection else { return }
                    Task { await model.upload(urls, to: selection.destination, expectedGeneration: selection.generation) }
                case .failure(let error):
                    let cocoaError = error as NSError
                    if !(cocoaError.domain == NSCocoaErrorDomain && cocoaError.code == NSUserCancelledError) {
                        model.error = error.localizedDescription
                    }
                }
            },
            onCancellation: {
                _ = model.finishFileSelection()
            }
        )
        .onChange(of: model.showFilePicker) { wasPresented, isPresented in
            if wasPresented && !isPresented {
                model.handleFilePickerDismissed()
            }
        }
        .onChange(of: model.snapshotGeneration) { _, _ in
            dropCoordinator.handleSnapshotGenerationChanged()
        }
        .onChange(of: model.destinations) { _, destinations in
            dropCoordinator.handleDestinationsChanged(destinations, model: model)
        }
        .onChange(of: hasBlockingModalForDrop) { _, blocked in
            if blocked { dropCoordinator.clearTarget() }
        }
        #endif
        .alert(L10n.tr("未能完成操作"), isPresented: Binding(get: { model.error != nil && model.modalErrorPresenterCount == 0 }, set: { if !$0 { model.error = nil } })) {
            Button(L10n.tr("好"), role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
        .task { await model.start() }
        .onChange(of: model.showSettings, initial: true) { _, requested in
            if requested { page = .settings; model.showSettings = false }
        }
        .onChange(of: model.showHistory, initial: true) { _, requested in
            if requested { page = .history; model.showHistory = false }
        }
        .onChange(of: model.showUploadTasks, initial: true) { _, requested in
            if requested { page = .upload; model.showUploadTasks = false }
        }
        #if os(macOS)
        // AppKit receives document-open events as one URL array. Installing a
        // SwiftUI single-URL handler here splits a Finder selection into batches.
        .onChange(of: model.showPlugins, initial: true) { _, requested in
            if requested { page = .plugins; model.showPlugins = false }
        }
        .onChange(of: page, initial: true) { _, current in
            model.isPluginsTabSelected = (current == .plugins)
        }
        .onChange(of: model.showHistorySearch, initial: true) { _, requested in
            guard requested else { return }
            model.showHistorySearch = false
            if page == .history {
                historySearchRequest += 1
            } else {
                page = .history
                // Let AppKit install the tab and restore its responder first.
                DispatchQueue.main.async {
                    guard page == .history else { return }
                    historySearchRequest += 1
                }
            }
        }
        #endif
    }

    #if os(iOS)
    private var activeIOSSheet: Binding<IOSModalSheet?> {
        Binding(
            get: { IOSModalSheet.resolve(showPlugins: model.showPlugins, showPro: model.showPro) },
            set: { IOSModalSheet.apply($0, to: model) }
        )
    }

    private var hasBlockingModalForDrop: Bool {
        model.showPlugins
            || model.showPro
            || model.showFilePicker
            || model.modalErrorPresenterCount > 0
            || model.error != nil
            || windowModalObserver.hasPresentedModal
    }
    #endif

    @ViewBuilder private var navigation: some View {
        #if os(macOS)
        MacWorkspace(selection: $page, pluginsBadgeCount: model.pluginUpdateAttentionCount) { item in
            AnyView(content(item)
                .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: .separatorColor).opacity(0.45)).frame(height: 0.5).allowsHitTesting(false) })
        }
        #else
        TabView(selection: $page) {
            ForEach([WorkspacePage.upload, .history, .destinations, .settings]) { item in
                Tab(item.title, systemImage: item.icon, value: Optional(item)) {
                    NavigationStack {
                        content(item).navigationTitle(item.title)
                            .navigationBarTitleDisplayMode(.large)
                    }
                }
                .badge(item == .settings ? model.pluginUpdateAttentionCount : 0)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .background(IOSWindowModalProbe(observer: windowModalObserver).allowsHitTesting(false))
        .modifier(
            IOSNativeDropTargetModifier(
                enabled: true,
                model: model,
                coordinator: dropCoordinator,
                hasBlockingModal: { hasBlockingModalForDrop },
                switchToUpload: { page = .upload }
            )
        )
        #endif
    }

    @ViewBuilder private func content(_ page: WorkspacePage) -> some View {
        switch page {
        case .upload:
            #if os(macOS)
            UploadView(model: model, addDestination: { self.page = .destinations },
                       managePlugins: { self.page = .plugins }, captureScreenshot: captureScreenshot)
            #else
            UploadView(model: model, addDestination: { self.page = .destinations },
                       managePlugins: { model.showPlugins = true }, captureScreenshot: captureScreenshot,
                       dropCoordinator: dropCoordinator)
            #endif
        case .history:
            #if os(macOS)
            HistoryView(model: model, searchRequest: $historySearchRequest)
            #else
            HistoryView(model: model)
            #endif
        case .destinations: DestinationsView(model: model)
        case .plugins: PluginsView(model: model)
        case .settings: PreferencesView(model: model)
        }
    }
}

#if os(macOS)
/// AppKit owns the window toolbar; each tab hosts a stable SwiftUI screen.
/// Uses macOS 26's unified titlebar with a single centered Liquid Glass tab capsule.
private struct MacWorkspace: NSViewControllerRepresentable {
    @Binding var selection: WorkspacePage?
    var pluginsBadgeCount: Int = 0
    let content: (WorkspacePage) -> AnyView

    func makeNSViewController(context: Context) -> WorkspaceTabController {
        let controller = WorkspaceTabController()
        controller.updatePluginsBadgeCount(pluginsBadgeCount)
        let initial = selection ?? .upload
        controller.installTabs(initialSelection: initial) { page in
            let host = NSHostingController(rootView: content(page))
            host.sizingOptions = []
            return host
        }
        controller.selectionChanged = { selection = $0 }
        return controller
    }

    func updateNSViewController(_ controller: WorkspaceTabController, context: Context) {
        controller.updateTabFactory { page in
            let host = NSHostingController(rootView: content(page))
            host.sizingOptions = []
            return host
        }
        controller.selectionChanged = { selection = $0 }
        controller.updatePluginsBadgeCount(pluginsBadgeCount)
        controller.configureWindow()
        let target = selection ?? .upload
        controller.applySwiftUISelectionIfNeeded(target)
    }
}

@MainActor @Observable
final class WorkspaceTabBarState {
    var selected: WorkspacePage = .upload
    var pluginsBadgeCount: Int = 0
}

struct MacWorkspaceTabBar: View {
    let state: WorkspaceTabBarState
    let select: (WorkspacePage) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var activeTabPill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(WorkspacePage.allCases) { page in
                let isSelected = state.selected == page
                let badgeCount = page == .plugins ? state.pluginsBadgeCount : 0
                Button {
                    select(page)
                } label: {
                    HStack(spacing: 5) {
                        // Reserve the widest (.semibold) glyph and symbol metrics so
                        // toggling selection never changes button or toolbar width.
                        Image(systemName: page.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .hidden()
                            .overlay {
                                Image(systemName: page.icon)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            }
                        Text(page.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .hidden()
                            .overlay {
                                Text(page.title)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        if badgeCount > 0 {
                            Text(PluginUpdateBadgeCopy.badgeText(for: badgeCount))
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, badgeCount > 9 ? 5 : 0)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Color.red, in: Capsule(style: .continuous))
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(isSelected ? UPicTheme.brandAzure : Color(nsColor: .labelColor).opacity(0.78))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background {
                        if isSelected {
                            Capsule(style: .continuous)
                                .fill(UPicTheme.brandAzure.opacity(colorScheme == .dark ? 0.22 : 0.13))
                                .matchedGeometryEffect(id: "activeTab", in: activeTabPill)
                        }
                    }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(MacPillButtonStyle(cornerRadius: 14, hoverTint: nil))
                .accessibilityLabel(page.title)
                .accessibilityValue(badgeCount > 0 ? PluginUpdateBadgeCopy.attentionSummary(count: badgeCount) : "")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
        .animation(.snappy(duration: 0.18), value: state.selected)
    }
}

final class WorkspaceTabController: NSTabViewController {
    private final class LazyTabContainerViewController: NSViewController {
        private var factory: (() -> NSViewController)?
        private var hostedController: NSViewController?

        init(factory: @escaping () -> NSViewController) {
            self.factory = factory
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) {
            fatalError("Lazy tab containers are created in code.")
        }

        override func loadView() {
            view = NSView()
        }

        override func viewWillAppear() {
            super.viewWillAppear()
            materializeIfNeeded()
        }

        func materializeIfNeeded() {
            guard hostedController == nil, let factory else { return }
            self.factory = nil
            loadViewIfNeeded()
            let child = factory()
            hostedController = child
            addChild(child)
            let childView = child.view
            childView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(childView)
            NSLayoutConstraint.activate([
                childView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                childView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                childView.topAnchor.constraint(equalTo: view.topAnchor),
                childView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
    }

    private static let toolbarIdentifier = NSToolbar.Identifier("com.svend.uPic.workspaceToolbar")
    private static let tabsItemIdentifier = NSToolbarItem.Identifier("com.svend.uPic.workspaceTabs")
    let tabBarState = WorkspaceTabBarState()
    private weak var tabsHostView: NSHostingView<MacWorkspaceTabBar>?
    private var lastAppliedSwiftUISelection: WorkspacePage = .upload
    private var isApplyingSwiftUISelection = false
    private var isInstallingTabs = false
    private var makeTabViewController: ((WorkspacePage) -> NSViewController)?
    private lazy var workspaceToolbar: NSToolbar = {
        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.centeredItemIdentifiers = [Self.tabsItemIdentifier]
        return toolbar
    }()
    var selectionChanged: ((WorkspacePage) -> Void)?

    override func viewDidAppear() {
        super.viewDidAppear()
        configureWindow()
    }

    func updateTabFactory(_ factory: @escaping (WorkspacePage) -> NSViewController) {
        makeTabViewController = factory
    }

    func updatePluginsBadgeCount(_ count: Int) {
        guard tabBarState.pluginsBadgeCount != count else { return }
        tabBarState.pluginsBadgeCount = count
        if let host = tabsHostView {
            host.invalidateIntrinsicContentSize()
            let size = host.fittingSize
            if host.frame.size != size {
                host.setFrameSize(size)
            }
        }
    }

    func installTabs(initialSelection: WorkspacePage, makeViewController: @escaping (WorkspacePage) -> NSViewController) {
        isInstallingTabs = true
        isApplyingSwiftUISelection = true
        defer {
            isInstallingTabs = false
            isApplyingSwiftUISelection = false
        }
        makeTabViewController = makeViewController
        tabStyle = .unspecified
        title = "uPic"
        canPropagateSelectedChildViewControllerTitle = false
        transitionOptions = []
        for page in WorkspacePage.allCases {
            let controller: NSViewController
            if page == initialSelection {
                controller = makeViewController(page)
            } else {
                controller = LazyTabContainerViewController { [weak self] in
                    self?.makeTabViewController?(page) ?? NSViewController()
                }
            }
            let item = NSTabViewItem(viewController: controller)
            item.identifier = page.rawValue
            item.label = page.title
            item.image = NSImage(systemSymbolName: page.icon, accessibilityDescription: page.title)
            addTabViewItem(item)
        }
        lastAppliedSwiftUISelection = initialSelection
        tabBarState.selected = initialSelection
        if let index = WorkspacePage.allCases.firstIndex(of: initialSelection), selectedTabViewItemIndex != index {
            selectedTabViewItemIndex = index
        }
    }

    private func materializeTabIfNeeded(at index: Int) {
        guard tabViewItems.indices.contains(index) else { return }
        (tabViewItems[index].viewController as? LazyTabContainerViewController)?.materializeIfNeeded()
    }

    func applySwiftUISelectionIfNeeded(_ page: WorkspacePage) {
        guard page != lastAppliedSwiftUISelection else { return }
        lastAppliedSwiftUISelection = page
        tabBarState.selected = page
        if let index = WorkspacePage.allCases.firstIndex(of: page) {
            materializeTabIfNeeded(at: index)
            if selectedTabViewItemIndex != index {
                isApplyingSwiftUISelection = true
                defer { isApplyingSwiftUISelection = false }
                selectedTabViewItemIndex = index
            }
        }
    }

    func configureWindow() {
        guard let window = view.window else { return }
        if window.toolbar !== workspaceToolbar {
            window.toolbar = workspaceToolbar
        }
        if window.toolbarStyle != .unified {
            window.toolbarStyle = .unified
        }
        // Automatic separators depend on the selected child's scroll layout.
        // Navigation belongs to the window and needs a consistent boundary.
        if window.titlebarSeparatorStyle != .line {
            window.titlebarSeparatorStyle = .line
        }
        if window.title != "uPic" {
            window.title = "uPic"
        }
    }

    func selectPage(_ page: WorkspacePage) {
        guard let index = WorkspacePage.allCases.firstIndex(of: page) else { return }
        lastAppliedSwiftUISelection = page
        tabBarState.selected = page
        materializeTabIfNeeded(at: index)
        if selectedTabViewItemIndex != index {
            isApplyingSwiftUISelection = true
            defer { isApplyingSwiftUISelection = false }
            selectedTabViewItemIndex = index
        }
        selectionChanged?(page)
    }

    override func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, willSelect: tabViewItem)
        guard !isInstallingTabs else { return }
        (tabViewItem?.viewController as? LazyTabContainerViewController)?.materializeIfNeeded()
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        configureWindow()
        guard !isApplyingSwiftUISelection else { return }
        guard let key = tabViewItem?.identifier as? String, let page = WorkspacePage(rawValue: key) else { return }
        lastAppliedSwiftUISelection = page
        tabBarState.selected = page
        // Do not mutate a SwiftUI Binding during its update pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastAppliedSwiftUISelection == page else { return }
            self.selectionChanged?(page)
        }
    }

    override func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.tabsItemIdentifier]
    }

    override func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.tabsItemIdentifier]
    }

    override func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard itemIdentifier == Self.tabsItemIdentifier else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = "uPic"
        let host = NSHostingView(rootView: MacWorkspaceTabBar(state: tabBarState) { [weak self] page in
            self?.selectPage(page)
        })
        host.sizingOptions = [.intrinsicContentSize]
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        tabsHostView = host
        item.view = host
        return item
    }
}

/// Native search editing retains the standard selection, Copy, Paste, and
/// cancellation behavior instead of installing window-wide key handlers.
struct MacSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let identifier: String
    var focusRequest = 0

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.searchChanged(_:))
        field.sendsWholeSearchString = false
        field.sendsSearchStringImmediately = true
        field.maximumRecents = 0
        field.controlSize = .regular
        return field
    }

    func updateNSView(_ field: SearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
        field.isEnabled = context.environment.isEnabled
        field.returnsToHistory = identifier == "history.search"
        field.setAccessibilityLabel(placeholder)
        field.setAccessibilityIdentifier(identifier)
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            field.requestSearchFocus()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 220, height: 28)
    }

    final class SearchField: NSSearchField {
        var returnsToHistory = false
        private var needsSearchFocus = false
        private weak var previousResult: NSView?
        private func rememberResults() {
            guard returnsToHistory, let current = window?.firstResponder as? NSView,
                  current !== self, !(current is NSTextView) else { return }
            previousResult = current
        }
        override func mouseDown(with event: NSEvent) {
            rememberResults()
            super.mouseDown(with: event)
        }
        func requestSearchFocus() {
            needsSearchFocus = true
            focusIfAttached()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusIfAttached()
        }
        override func viewDidUnhide() {
            super.viewDidUnhide()
            focusIfAttached()
        }
        private func focusIfAttached() {
            guard needsSearchFocus, window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.needsSearchFocus, !self.isHiddenOrHasHiddenAncestor,
                      let window = self.window else { return }
                self.rememberResults()
                if window.makeFirstResponder(self), self.currentEditor() != nil { self.needsSearchFocus = false }
            }
        }

        func returnToResults() {
            needsSearchFocus = false
            guard let window else { return }
            if let previousResult, previousResult.window === window, previousResult.acceptsFirstResponder,
               !previousResult.isHiddenOrHasHiddenAncestor,
               window.makeFirstResponder(previousResult) { return }
            if let next = nextValidKeyView, next !== self, window.makeFirstResponder(next) { return }
            window.makeFirstResponder(nil)
        }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var lastFocusRequest = 0
        init(text: Binding<String>) { self.text = text }
        @objc func searchChanged(_ sender: NSSearchField) { text.wrappedValue = sender.stringValue }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let field = control as? SearchField, field.returnsToHistory, !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
                break
            case #selector(NSResponder.cancelOperation(_:)) where textView.string.isEmpty:
                break
            default:
                return false
            }
            text.wrappedValue = textView.string
            field.returnToResults()
            return true
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
#endif
