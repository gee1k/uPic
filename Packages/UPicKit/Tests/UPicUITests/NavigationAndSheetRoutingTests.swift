import Foundation
import Testing
import UPicDomain
import UPicEngine
@testable import UPicUI
#if os(macOS)
import AppKit
#endif

@Suite @MainActor struct NavigationAndSheetRoutingTests {
    #if os(macOS)
    @Test func macWorkspaceTabControllerDoesNotResetColdLaunchSelectionToUpload() async throws {
        // Case 1: Cold launch already targeting .plugins (e.g. Finder double-click on .upicplugin).
        let pluginController = WorkspaceTabController()
        var observedFromPlugins: [WorkspacePage] = []
        pluginController.selectionChanged = { observedFromPlugins.append($0) }
        pluginController.installTabs(initialSelection: .plugins) { _ in NSViewController() }

        // Drain the main queue to ensure no stale async didSelect(.upload) fires.
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))

        #expect(pluginController.tabBarState.selected == .plugins)
        #expect(pluginController.selectedTabViewItemIndex == WorkspacePage.allCases.firstIndex(of: .plugins))
        #expect(observedFromPlugins.isEmpty)

        // Case 2: Cold launch starts on .upload and RootView.onChange immediately selects .settings.
        let settingsController = WorkspaceTabController()
        var observedFromSettings: [WorkspacePage] = []
        settingsController.installTabs(initialSelection: .upload) { _ in NSViewController() }
        settingsController.selectionChanged = { observedFromSettings.append($0) }
        settingsController.applySwiftUISelectionIfNeeded(.settings)

        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))

        #expect(settingsController.tabBarState.selected == .settings)
        #expect(settingsController.selectedTabViewItemIndex == WorkspacePage.allCases.firstIndex(of: .settings))
        #expect(observedFromSettings.isEmpty)

        // Case 3: Toolbar click (.history) followed immediately by SwiftUI switch (.plugins)
        // never gets overwritten by a stale async didSelect(.history).
        settingsController.selectPage(.history)
        settingsController.applySwiftUISelectionIfNeeded(.plugins)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))

        #expect(settingsController.tabBarState.selected == .plugins)
        #expect(settingsController.selectedTabViewItemIndex == WorkspacePage.allCases.firstIndex(of: .plugins))
        #expect(observedFromSettings == [.history])
    }
    #endif

    @Test func appModelShowHistoryAndUnifiedIOSSheetRouting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-routing-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let model = try AppModel(directory: root.appendingPathComponent("library"), checkpoints: MemoryUploadCheckpointStore())
        #expect(model.showHistory == false)
        model.showHistory = true
        #expect(model.showHistory == true)
        model.showHistory = false
        #expect(model.showHistory == false)

        // Unified iOS sheet enum resolution & dismissal.
        #expect(IOSModalSheet.resolve(showPlugins: false, showPro: false) == nil)
        #expect(IOSModalSheet.resolve(showPlugins: false, showPro: true) == .pro)
        #expect(IOSModalSheet.resolve(showPlugins: true, showPro: false) == .plugins)
        #expect(IOSModalSheet.resolve(showPlugins: true, showPro: true) == .plugins)

        // Opening a .upicplugin while ProView is open dismisses showPro and opens Plugins.
        let pluginFile = root.appendingPathComponent("demo.upicplugin")
        try Data("zip".utf8).write(to: pluginFile)
        model.showPro = true
        #expect(IOSModalSheet.resolve(showPlugins: model.showPlugins, showPro: model.showPro) == .pro)

        let request = model.requestExternalPluginInstall(pluginFile)
        #expect(request?.url == pluginFile)
        #expect(model.showPro == false)
        #expect(model.showPlugins == true)
        #expect(model.pendingExternalPluginInstall?.url == pluginFile)
        #expect(IOSModalSheet.resolve(showPlugins: model.showPlugins, showPro: model.showPro) == .plugins)

        // Dismissing the active sheet clears showPlugins cleanly without reviving showPro.
        IOSModalSheet.apply(nil, to: model)
        #expect(model.showPlugins == false)
        #expect(model.showPro == false)
        #expect(IOSModalSheet.resolve(showPlugins: model.showPlugins, showPro: model.showPro) == nil)
    }
}
