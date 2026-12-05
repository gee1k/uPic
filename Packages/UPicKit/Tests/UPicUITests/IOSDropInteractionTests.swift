#if os(iOS)
import Foundation
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers
import UPicDomain
import UPicPlugins
@testable import UPicUI

@Suite(.serialized) @MainActor
struct IOSDropInteractionTests {
    @Test func sessionDidEndAndSceneDeactivationAlwaysClearDropOverlay() async throws {
        let fixture = try DropInteractionFixture(); defer { fixture.clean() }
        let model = try await fixture.makeReadyModel()
        let coordinator = IOSAppDropCoordinator()
        @MainActor final class ModalState { var isBlocked = false }
        let modalState = ModalState()
        var switchedToUpload = 0

        let controller = IOSAppDropInteractionController(
            model: model,
            coordinator: coordinator,
            hasBlockingModal: { modalState.isBlocked },
            switchToUpload: { switchedToUpload += 1 }
        )
        defer { controller.tearDown() }

        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.attach(to: hostView)
        let interaction = try #require(controller.dropInteraction)
        #expect(hostView.interactions.contains { $0 === interaction })

        // 1. Supported photo drop is accepted; web-URL-only drop is rejected cleanly.
        let photoSession = MockUIDropSession(typeIdentifiers: [UTType.png.identifier])
        let webURLProvider = NSItemProvider()
        webURLProvider.registerDataRepresentation(forTypeIdentifier: UTType.url.identifier, visibility: .all) { completion in
            completion(Data("https://example.com".utf8), nil)
            return nil
        }
        let webURLSession = MockUIDropSession(providers: [webURLProvider])
        #expect(controller.dropInteraction(interaction, canHandle: photoSession))
        #expect(!controller.dropInteraction(interaction, canHandle: webURLSession))

        // 2. sessionDidEnd clears targetedIntent even when UIKit skips sessionDidExit
        // (exact sequence when cancelling a drag via Home swipe / App Switcher).
        controller.dropInteraction(interaction, sessionDidEnter: photoSession)
        #expect(coordinator.targetedIntent == .upload)
        let updateProposal = controller.dropInteraction(interaction, sessionDidUpdate: photoSession)
        #expect(updateProposal.operation == .copy)
        controller.dropInteraction(interaction, sessionDidEnd: photoSession)
        #expect(coordinator.targetedIntent == nil)

        // 3. UIApplication.willResignActiveNotification clears hover immediately.
        let secondSession = MockUIDropSession(typeIdentifiers: [UTType.png.identifier])
        controller.dropInteraction(interaction, sessionDidEnter: secondSession)
        #expect(coordinator.targetedIntent == .upload)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        #expect(coordinator.targetedIntent == nil)

        // 4. UIScene.willDeactivateNotification clears hover immediately.
        let thirdSession = MockUIDropSession(typeIdentifiers: [UTType.png.identifier])
        controller.dropInteraction(interaction, sessionDidEnter: thirdSession)
        #expect(coordinator.targetedIntent == .upload)
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: nil)
        #expect(coordinator.targetedIntent == nil)

        // 5. Opening a blocking modal rejects updates and clears the overlay.
        let fourthSession = MockUIDropSession(typeIdentifiers: [UTType.png.identifier])
        controller.dropInteraction(interaction, sessionDidEnter: fourthSession)
        #expect(coordinator.targetedIntent == .upload)
        modalState.isBlocked = true
        let blockedProposal = controller.dropInteraction(interaction, sessionDidUpdate: fourthSession)
        #expect(blockedProposal.operation == .forbidden)
        #expect(coordinator.targetedIntent == nil)
        #expect(!controller.dropInteraction(interaction, canHandle: fourthSession))
        modalState.isBlocked = false

        // 6. Backgrounding after performDrop does not cancel an in-flight upload preparation.
        let slowProvider = HoldingFileProvider(typeIdentifier: UTType.png.identifier)
        let dropSession = MockUIDropSession(providers: [slowProvider])
        controller.dropInteraction(interaction, performDrop: dropSession)
        await slowProvider.waitUntilRequested()
        #expect(switchedToUpload == 1)
        #expect(coordinator.targetedIntent == nil)
        #expect(coordinator.isPreparing)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(coordinator.isPreparing)
        coordinator.cancel()
        await coordinator.waitForCurrentDrop()
        #expect(!coordinator.isPreparing)
    }

    @Test func settingsFormInLiveRootViewAllowsImmediateDropAndBlocksReassignment() async throws {
        let window = try #require(activeKeyWindow())
        let tabBarController = try #require(findDescendant(of: UITabBarController.self, in: window.rootViewController))
        let previousIndex = tabBarController.selectedIndex
        defer {
            tabBarController.selectedIndex = previousIndex
            pumpRunLoop(0.15)
        }

        // Open Settings tab directly (index 3: Upload, History, Destinations, Settings).
        tabBarController.selectedIndex = 3
        pumpRunLoop(0.45)

        let settingsCollectionViews = findViews(of: UICollectionView.self, in: window)
        #expect(!settingsCollectionViews.isEmpty)
        for collectionView in settingsCollectionViews {
            #expect(collectionView.dropDelegate == nil)
            let dropInteractions = collectionView.interactions.compactMap { $0 as? UIDropInteraction }
            #expect(dropInteractions.isEmpty)
        }

        // Hit-test the center of the Settings Form; the first UIDropInteraction in the
        // responder/superview chain must be our native IOSAppDropInteractionController.
        let centerPoint = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let hitView = try #require(window.hitTest(centerPoint, with: nil))
        let firstDropInteraction = try #require(firstAncestorDropInteraction(from: hitView))
        let controller = try #require(firstDropInteraction.delegate as? IOSAppDropInteractionController)

        // Drive a .upicplugin session directly (always accepted regardless of configured destinations).
        let pluginProvider = NSItemProvider()
        pluginProvider.suggestedName = "probe.upicplugin"
        pluginProvider.registerFileRepresentation(
            forTypeIdentifier: UTType.upicPluginIdentifier,
            fileOptions: [],
            visibility: .all
        ) { _ in nil }
        let pluginSession = MockUIDropSession(providers: [pluginProvider])

        #expect(controller.dropInteraction(firstDropInteraction, canHandle: pluginSession))
        controller.dropInteraction(firstDropInteraction, sessionDidEnter: pluginSession)
        let proposal = controller.dropInteraction(firstDropInteraction, sessionDidUpdate: pluginSession)
        #expect(proposal.operation == .copy)
        #expect(controller.coordinator.targetedIntent == .pluginInstall)

        // Cancelling without sessionDidExit (sessionDidEnd only) must immediately clear the overlay.
        controller.dropInteraction(firstDropInteraction, sessionDidEnd: pluginSession)
        #expect(controller.coordinator.targetedIntent == nil)

        // Even if SwiftUI re-assigns collectionView.dropDelegate during a Form update,
        // our passthrough observer clears it back to nil immediately.
        let dummyDropDelegate = DummyCollectionViewDropDelegate()
        let settingsCollectionView = try #require(settingsCollectionViews.first)
        settingsCollectionView.dropDelegate = dummyDropDelegate
        #expect(settingsCollectionView.dropDelegate == nil)

        // Switching away and returning to Settings preserves drop passthrough.
        tabBarController.selectedIndex = 0
        pumpRunLoop(0.25)
        tabBarController.selectedIndex = 3
        pumpRunLoop(0.35)
        for collectionView in findViews(of: UICollectionView.self, in: window) {
            #expect(collectionView.dropDelegate == nil)
            #expect(collectionView.interactions.compactMap { $0 as? UIDropInteraction }.isEmpty)
        }
    }

    @Test func pluginsListClearsCollectionViewDropDelegate() async throws {
        let fixture = try DropInteractionFixture(); defer { fixture.clean() }
        let model = try await fixture.makeReadyModel()
        let keyWindow = try #require(activeKeyWindow())
        let scene = try #require(keyWindow.windowScene)

        let hostWindow = UIWindow(windowScene: scene)
        hostWindow.frame = keyWindow.bounds
        let hostController = UIHostingController(rootView: NavigationStack { PluginsView(model: model) })
        hostWindow.rootViewController = hostController
        hostWindow.isHidden = false
        hostWindow.layoutIfNeeded()
        defer {
            hostWindow.isHidden = true
            hostWindow.rootViewController = nil
        }

        pumpRunLoop(0.45)

        let collectionViews = findViews(of: UICollectionView.self, in: hostWindow)
        #expect(!collectionViews.isEmpty)
        for collectionView in collectionViews {
            #expect(collectionView.dropDelegate == nil)
            #expect(collectionView.interactions.compactMap { $0 as? UIDropInteraction }.isEmpty)
        }
    }

    // MARK: - Helpers

    private func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    private func pumpRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func findDescendant<T: UIViewController>(of type: T.Type, in root: UIViewController?) -> T? {
        guard let root else { return nil }
        if let match = root as? T { return match }
        for child in root.children {
            if let match = findDescendant(of: type, in: child) { return match }
        }
        return nil
    }

    private func findViews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let match = root as? T { result.append(match) }
        for subview in root.subviews {
            result.append(contentsOf: findViews(of: type, in: subview))
        }
        return result
    }

    private func firstAncestorDropInteraction(from view: UIView) -> UIDropInteraction? {
        var current: UIView? = view
        while let node = current {
            if let interaction = node.interactions.compactMap({ $0 as? UIDropInteraction }).first {
                return interaction
            }
            current = node.superview
        }
        return nil
    }
}

private struct DropInteractionFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDropInteractionTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @MainActor
    func makeReadyModel() async throws -> AppModel {
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        let model = try AppModel(directory: libraryRoot, preparationAccessCheck: { true })

        let pluginDir = root.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let manifest = PluginManifest(
            id: "test.upic.interaction",
            name: "Interaction Test",
            version: "1.0.0",
            publisher: "Local tests",
            description: "No network"
        )
        try JSONEncoder().encode(manifest).write(to: pluginDir.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('NO_NET');} function finishUpload(){throw new Error('NO_NET');}".utf8)
            .write(to: pluginDir.appendingPathComponent("plugin.js"))

        let installed = try await model.catalog.install(from: pluginDir)
        try await model.catalog.setTrusted(installed, trusted: true)
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(
            Destination(name: "Test Target", pluginID: manifest.id),
            intent: .create,
            expectedGeneration: generation
        )
        await model.refresh()
        model.selectedDestinationID = destination.id
        return model
    }

    func clean() {
        try? FileManager.default.removeItem(at: root)
    }
}

private final class MockUIDropSession: NSObject, UIDropSession {
    let items: [UIDragItem]
    let localDragSession: (any UIDragSession)? = nil
    var progressIndicatorStyle: UIDropSessionProgressIndicatorStyle = .default
    let progress = Progress(totalUnitCount: 1)
    let allowsMoveOperation = false
    let isRestrictedToDraggingApplication = false

    init(providers: [NSItemProvider]) {
        self.items = providers.map { UIDragItem(itemProvider: $0) }
        super.init()
    }

    convenience init(typeIdentifiers: [String]) {
        let provider = NSItemProvider()
        for identifier in typeIdentifiers {
            provider.registerDataRepresentation(forTypeIdentifier: identifier, visibility: .all) { completion in
                completion(Data([1, 2, 3, 4]), nil)
                return nil
            }
        }
        self.init(providers: [provider])
    }

    func location(in view: UIView) -> CGPoint { .zero }

    func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool {
        items.contains { item in
            typeIdentifiers.contains { item.itemProvider.hasItemConformingToTypeIdentifier($0) }
        }
    }

    func canLoadObjects(ofClass aClass: any NSItemProviderReading.Type) -> Bool {
        items.contains { $0.itemProvider.canLoadObject(ofClass: aClass) }
    }

    func loadObjects(
        ofClass aClass: any NSItemProviderReading.Type,
        completion: @escaping ([any NSItemProviderReading]) -> Void
    ) -> Progress {
        completion([])
        return progress
    }
}

private final class DummyCollectionViewDropDelegate: NSObject, UICollectionViewDropDelegate {
    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {}
}

private final class HoldingFileProvider: NSItemProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(typeIdentifier: String) {
        super.init()
        registerFileRepresentation(forTypeIdentifier: typeIdentifier, fileOptions: [], visibility: .all) { _ in nil }
    }

    override func loadFileRepresentation(
        forTypeIdentifier typeIdentifier: String,
        completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        progress.cancellationHandler = {
            completionHandler(nil, CancellationError())
        }
        lock.lock()
        requested = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
        return progress
    }

    func waitUntilRequested() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if requested {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}
#endif
