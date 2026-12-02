#if os(macOS)
import AppKit
import SwiftUI

/// AppKit completes an open panel on both confirmation and cancellation.
/// SwiftUI's file importer can dismiss on Escape without delivering completion,
/// leaving the upload selection reserved and blocking the next button press.
struct MacUploadFilePicker: NSViewRepresentable {
    let model: AppModel
    // RootView reads this ID so model presentation changes invalidate the bridge.
    let requestID: UUID?

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> WindowAnchor {
        let view = WindowAnchor()
        context.coordinator.anchor = view
        view.windowChanged = { [weak coordinator = context.coordinator] in coordinator?.update() }
        return view
    }

    func updateNSView(_ view: WindowAnchor, context: Context) {
        guard requestID == model.presentedFileSelectionID else { return }
        context.coordinator.update()
    }

    static func dismantleNSView(_ view: WindowAnchor, coordinator: Coordinator) {
        view.windowChanged = nil
        coordinator.dismiss()
    }

    final class WindowAnchor: NSView {
        var windowChanged: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?()
        }
    }

    @MainActor final class Coordinator {
        let model: AppModel
        weak var anchor: WindowAnchor?
        private var panel: NSOpenPanel?
        private var panelRequestID: UUID?
        private var presentationTask: Task<Void, Never>?
        private var isDismantled = false

        init(model: AppModel) { self.model = model }

        func update() {
            guard !isDismantled else { return }
            if let panel, panelRequestID != model.presentedFileSelectionID || anchor?.window == nil { panel.cancel(nil) }
            guard panel == nil, presentationTask == nil, model.presentedFileSelectionID != nil else { return }
            // Present outside SwiftUI's representable update, after its anchor
            // has joined the window. The window callback retries if necessary.
            presentationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                presentationTask = nil
                guard !Task.isCancelled, !isDismantled, let window = anchor?.window,
                      let requestID = model.presentedFileSelectionID, panel == nil else { return }
                let openPanel = NSOpenPanel()
                openPanel.canChooseFiles = true
                openPanel.canChooseDirectories = false
                openPanel.allowsMultipleSelection = true
                panel = openPanel
                panelRequestID = requestID
                openPanel.beginSheetModal(for: window) { [weak self, weak openPanel] response in
                    guard let self else { return }
                    let urls = response == .OK ? openPanel?.urls ?? [] : []
                    panel = nil
                    panelRequestID = nil
                    guard let selection = model.finishFileSelection(requestID: requestID) else {
                        update()
                        return
                    }
                    guard !urls.isEmpty else { return }
                    Task { await model.upload(urls, to: selection.destination, expectedGeneration: selection.generation) }
                }
            }
        }

        func dismiss() {
            isDismantled = true
            presentationTask?.cancel()
            presentationTask = nil
            if let requestID = panelRequestID { _ = model.finishFileSelection(requestID: requestID) }
            panel?.cancel(nil)
        }
    }
}
#endif
