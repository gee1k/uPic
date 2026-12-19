import UPicLocalization
import SwiftUI

/// Opens the existing manager in place, preserving the destination editor's
/// draft while a missing or disabled plugin is restored.
struct PluginManagementSheet: View {
    let model: AppModel
    @State private var registeredErrorPresenter = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            #if os(macOS)
            PluginsView(model: model, isModalSheet: true, onClose: { dismiss() })
                .frame(width: 660, height: 540)
            #else
            NavigationStack {
                PluginsView(model: model, isModalSheet: true)
                    .navigationTitle(L10n.tr("插件"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.tr("完成")) { dismiss() }
                                .accessibilityIdentifier("destination.plugins.done")
                        }
                    }
            }
            #endif
        }
        .onAppear {
            guard !registeredErrorPresenter else { return }
            registeredErrorPresenter = true
            model.modalErrorPresenterCount += 1
        }
        .onDisappear {
            guard registeredErrorPresenter else { return }
            registeredErrorPresenter = false
            model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
        }
        .alert(L10n.tr("未能完成插件操作"), isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) {
            Button(L10n.tr("好"), role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}
