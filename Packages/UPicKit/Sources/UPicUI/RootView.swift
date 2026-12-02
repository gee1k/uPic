import SwiftUI
import UPicLocalization
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

private enum Page: String, CaseIterable, Identifiable {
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

public struct RootView: View {
    @Bindable private var model: AppModel
    @State private var page: Page? = .upload
    #if os(macOS)
    @State private var historySearchRequest = 0
    #endif
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        navigation
        #if os(macOS)
        .background(MacUploadFilePicker(model: model, requestID: model.presentedFileSelectionID).frame(width: 0, height: 0))
        #else
        .fileImporter(isPresented: $model.showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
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
        }
        #endif
        .sheet(isPresented: $model.showPro) { ProView(model: model) }
        .alert(L10n.tr("未能完成操作"), isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button(L10n.tr("好"), role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
        .task { await model.start() }
        .onChange(of: model.showSettings, initial: true) { _, requested in
            if requested { page = .settings; model.showSettings = false }
        }
        .onChange(of: model.showUploadTasks, initial: true) { _, requested in
            if requested { page = .upload; model.showUploadTasks = false }
        }
        #if os(iOS)
        .onOpenURL { url in model.requestExternalUpload([url]) }
        #endif
        #if os(macOS)
        // AppKit receives document-open events as one URL array. Installing a
        // SwiftUI single-URL handler here splits a Finder selection into batches.
        .onChange(of: model.showHistorySearch, initial: true) { _, requested in
            if requested {
                page = .history
                historySearchRequest += 1
                model.showHistorySearch = false
            }
        }
        #endif
    }

    @ViewBuilder private var navigation: some View {
        #if os(macOS)
        MacWorkspace(selection: $page) { item in
            AnyView(content(item)
                .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: .separatorColor).opacity(0.45)).frame(height: 0.5).allowsHitTesting(false) })
        }
        #else
        TabView(selection: $page) {
            ForEach([Page.upload, .history, .destinations, .settings]) { item in
                Tab(item.title, systemImage: item.icon, value: Optional(item)) {
                    NavigationStack {
                        content(item).navigationTitle(item.title)
                            .navigationBarTitleDisplayMode(.large)
                    }
                }
            }
        }.tabViewStyle(.sidebarAdaptable)
        #endif
    }

    @ViewBuilder private func content(_ page: Page) -> some View {
        switch page {
        case .upload: UploadView(model: model, addDestination: { self.page = .destinations }, managePlugins: { self.page = .plugins })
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
/// This gives the desktop app native preference-style navigation and density.
private struct MacWorkspace: NSViewControllerRepresentable {
    @Binding var selection: Page?
    let content: (Page) -> AnyView

    func makeNSViewController(context: Context) -> WorkspaceTabController {
        let controller = WorkspaceTabController()
        controller.tabStyle = .toolbar
        controller.title = "uPic"
        controller.canPropagateSelectedChildViewControllerTitle = false
        controller.transitionOptions = []
        for page in Page.allCases {
            let host = NSHostingController(rootView: content(page))
            host.sizingOptions = []
            let item = NSTabViewItem(viewController: host)
            item.identifier = page.rawValue
            item.label = page.title
            item.image = NSImage(systemSymbolName: page.icon, accessibilityDescription: page.title)
            controller.addTabViewItem(item)
        }
        controller.selectionChanged = { selection = $0 }
        return controller
    }

    func updateNSViewController(_ controller: WorkspaceTabController, context: Context) {
        controller.selectionChanged = { selection = $0 }
        controller.configureWindow()
        if let index = Page.allCases.firstIndex(of: selection ?? .upload), controller.selectedTabViewItemIndex != index {
            controller.selectedTabViewItemIndex = index
        }
    }
}

private final class WorkspaceTabController: NSTabViewController {
    var selectionChanged: ((Page) -> Void)?

    override func viewDidAppear() {
        super.viewDidAppear()
        configureWindow()
    }

    func configureWindow() {
        guard let window = view.window else { return }
        window.toolbarStyle = .preference
        // Automatic separators depend on the selected child's scroll layout.
        // Navigation belongs to the window and needs a consistent boundary.
        window.titlebarSeparatorStyle = .line
        window.toolbar?.displayMode = .iconAndLabel
        window.toolbar?.allowsUserCustomization = false
        window.title = "uPic"
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        configureWindow()
        guard let key = tabViewItem?.identifier as? String, let page = Page(rawValue: key) else { return }
        // Do not mutate a SwiftUI Binding during its update pass.
        DispatchQueue.main.async { [weak self] in self?.selectionChanged?(page) }
    }

    override func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + super.toolbarDefaultItemIdentifiers(toolbar) + [.flexibleSpace]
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
        private var needsSearchFocus = false
        func requestSearchFocus() {
            needsSearchFocus = true
            focusIfAttached()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusIfAttached()
        }
        private func focusIfAttached() {
            guard needsSearchFocus, window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.needsSearchFocus, let window = self.window else { return }
                self.needsSearchFocus = false
                window.makeFirstResponder(self)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var lastFocusRequest = 0
        init(text: Binding<String>) { self.text = text }
        @objc func searchChanged(_ sender: NSSearchField) { text.wrappedValue = sender.stringValue }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
#endif
