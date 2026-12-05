#if os(iOS)
import SwiftUI
import UIKit
import UPicLocalization

/// Native UIKit drop interaction controller for app-wide iOS drag-and-drop.
///
/// Unlike SwiftUI's `DropDelegate`, `UIDropInteractionDelegate` guarantees
/// `dropInteraction(_:sessionDidEnd:)` and `dropInteraction(_:concludeDrop:)`
/// even when the user cancels a drag via Home swipe, App Switcher, or app switch.
/// Combined with scene/application deactivation observers, the drop overlay can
/// never remain stuck after a cancelled external drag.
@MainActor
final class IOSAppDropInteractionController: NSObject, UIDropInteractionDelegate {
    var model: AppModel
    var coordinator: IOSAppDropCoordinator
    var hasBlockingModal: @MainActor () -> Bool
    var switchToUpload: @MainActor () -> Void

    private(set) weak var attachedView: UIView?
    private(set) var dropInteraction: UIDropInteraction?
    private nonisolated(unsafe) var lifecycleTokens: [NSObjectProtocol] = []

    init(
        model: AppModel,
        coordinator: IOSAppDropCoordinator,
        hasBlockingModal: @escaping @MainActor () -> Bool,
        switchToUpload: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.coordinator = coordinator
        self.hasBlockingModal = hasBlockingModal
        self.switchToUpload = switchToUpload
        super.init()
        installLifecycleObservers()
    }

    deinit {
        let tokens = lifecycleTokens
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func attach(to view: UIView?) {
        if attachedView === view {
            if let view, let dropInteraction,
               !view.interactions.contains(where: { $0 === dropInteraction }) {
                view.addInteraction(dropInteraction)
            }
            return
        }
        detach()
        guard let view else { return }
        let interaction = UIDropInteraction(delegate: self)
        interaction.allowsSimultaneousDropSessions = true
        view.addInteraction(interaction)
        attachedView = view
        dropInteraction = interaction
    }

    func detach() {
        if let view = attachedView, let dropInteraction {
            view.removeInteraction(dropInteraction)
        }
        attachedView = nil
        dropInteraction = nil
        coordinator.clearTarget()
    }

    func tearDown() {
        detach()
        let tokens = lifecycleTokens
        lifecycleTokens.removeAll()
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        let appNotifications: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification
        ]
        for name in appNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.coordinator.handleSceneDeactivated()
                }
            }
            lifecycleTokens.append(token)
        }

        let sceneNotifications: [Notification.Name] = [
            UIScene.willDeactivateNotification,
            UIScene.didEnterBackgroundNotification
        ]
        for name in sceneNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let sceneID = (notification.object as? AnyObject).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self, self.matchesAttachedScene(sceneID) else { return }
                    self.coordinator.handleSceneDeactivated()
                }
            }
            lifecycleTokens.append(token)
        }
    }

    private func matchesAttachedScene(_ sceneID: ObjectIdentifier?) -> Bool {
        guard let sceneID else { return true }
        guard let attachedScene = attachedView?.window?.windowScene else { return true }
        return sceneID == ObjectIdentifier(attachedScene)
    }

    private func providers(from session: UIDropSession) -> [NSItemProvider] {
        session.items.map(\.itemProvider)
    }

    // MARK: - UIDropInteractionDelegate

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        let providers = providers(from: session)
        let intent = IOSDropFiles.classify(providers)
        return coordinator.canAccept(
            intent: intent,
            model: model,
            hasBlockingModal: hasBlockingModal()
        )
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
        let providers = providers(from: session)
        _ = coordinator.updateTarget(
            providers: providers,
            model: model,
            hasBlockingModal: hasBlockingModal(),
            sessionID: ObjectIdentifier(session)
        )
    }

    func dropInteraction(
        _ interaction: UIDropInteraction,
        sessionDidUpdate session: UIDropSession
    ) -> UIDropProposal {
        let providers = providers(from: session)
        let accepted = coordinator.updateTarget(
            providers: providers,
            model: model,
            hasBlockingModal: hasBlockingModal(),
            sessionID: ObjectIdentifier(session)
        )
        return UIDropProposal(operation: accepted ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
        coordinator.clearTarget(sessionID: ObjectIdentifier(session))
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        let providers = providers(from: session)
        _ = coordinator.performDrop(
            providers: providers,
            model: model,
            hasBlockingModal: hasBlockingModal(),
            switchToUpload: switchToUpload
        )
    }

    func dropInteraction(_ interaction: UIDropInteraction, concludeDrop session: UIDropSession) {
        coordinator.clearTarget(sessionID: ObjectIdentifier(session))
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
        coordinator.clearTarget(sessionID: ObjectIdentifier(session))
    }
}

struct IOSNativeDropTargetModifier: ViewModifier {
    let enabled: Bool
    let model: AppModel
    let coordinator: IOSAppDropCoordinator
    let hasBlockingModal: @MainActor () -> Bool
    let switchToUpload: @MainActor () -> Void

    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        if enabled {
            content
                .background(
                    IOSNativeDropAnchorView(
                        model: model,
                        coordinator: coordinator,
                        hasBlockingModal: hasBlockingModal,
                        switchToUpload: switchToUpload
                    )
                    .allowsHitTesting(false)
                )
                .overlay {
                    if let intent = coordinator.targetedIntent, !hasBlockingModal() {
                        IOSAppDropOverlay(
                            intent: intent,
                            destinationName: model.selectedDestination?.name
                        )
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        coordinator.handleSceneDeactivated()
                    }
                }
        } else {
            content
        }
    }
}

private struct IOSNativeDropAnchorView: UIViewRepresentable {
    let model: AppModel
    let coordinator: IOSAppDropCoordinator
    let hasBlockingModal: @MainActor () -> Bool
    let switchToUpload: @MainActor () -> Void

    func makeCoordinator() -> IOSAppDropInteractionController {
        IOSAppDropInteractionController(
            model: model,
            coordinator: coordinator,
            hasBlockingModal: hasBlockingModal,
            switchToUpload: switchToUpload
        )
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        let controller = context.coordinator
        view.onTargetViewChange = { targetView in
            controller.attach(to: targetView)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        let controller = context.coordinator
        controller.model = model
        controller.coordinator = coordinator
        controller.hasBlockingModal = hasBlockingModal
        controller.switchToUpload = switchToUpload
        uiView.onTargetViewChange = { targetView in
            controller.attach(to: targetView)
        }
        uiView.refreshTargetAttachment()
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: IOSAppDropInteractionController) {
        uiView.onTargetViewChange = nil
        coordinator.tearDown()
    }

    final class AnchorView: UIView {
        var onTargetViewChange: ((UIView?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            refreshTargetAttachment()
            if window != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.refreshTargetAttachment()
                }
            }
        }

        func refreshTargetAttachment() {
            guard window != nil else {
                onTargetViewChange?(nil)
                return
            }
            let target = nearestEnclosingViewController?.view ?? window?.rootViewController?.view
            onTargetViewChange?(target)
        }
    }
}

struct IOSAppDropOverlay: View {
    let intent: IOSDropFiles.DropIntent
    let destinationName: String?

    var body: some View {
        ZStack {
            UPicTheme.brandAzure.opacity(0.14).ignoresSafeArea()
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    UPicTheme.brandAzure.opacity(0.45),
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .padding(12)
            VStack(spacing: 10) {
                UPicCloudMark(size: 56)
                Text(intent == .pluginInstall ? L10n.tr("安装插件") : L10n.tr("松开即可上传"))
                    .font(.headline)
                if intent != .pluginInstall, let destinationName, !destinationName.isEmpty {
                    Text(L10n.tr("上传到 \(destinationName)"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(UPicTheme.brandAzure.opacity(0.35), lineWidth: 1.5)
            }
            .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
        }
        .allowsHitTesting(false)
        .accessibilityIdentifier("app.dropOverlay")
    }
}

@MainActor
final class IOSWindowModalObserver {
    weak var window: UIWindow?

    var hasPresentedModal: Bool {
        guard let root = window?.rootViewController else { return false }
        return containsPresentedModal(in: root)
    }

    private func containsPresentedModal(in controller: UIViewController) -> Bool {
        var current = controller.presentedViewController
        while let presented = current {
            if !(presented is UISearchController) && !presented.isBeingDismissed {
                return true
            }
            current = presented.presentedViewController
        }
        for child in controller.children where !(child is UISearchController) {
            if containsPresentedModal(in: child) {
                return true
            }
        }
        return false
    }
}

struct IOSWindowModalProbe: UIViewRepresentable {
    let observer: IOSWindowModalObserver

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowChange = { [observer] window in
            observer.window = window
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        observer.window = uiView.window
    }

    final class ProbeView: UIView {
        var onWindowChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window)
        }
    }
}

extension View {
    /// Clears SwiftUI's automatic unused `UICollectionView.dropDelegate` on iOS
    /// `Form` / `List` screens so external file/photo drops are not silently
    /// swallowed with `.cancel` before reaching the app-wide drop interaction.
    func iosAllowAppDropThroughList() -> some View {
        background(IOSListDropPassthroughView().allowsHitTesting(false))
    }
}

private struct IOSListDropPassthroughView: UIViewRepresentable {
    func makeUIView(context: Context) -> PassthroughAnchorView {
        let view = PassthroughAnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: PassthroughAnchorView, context: Context) {
        uiView.disableScopedListDropDelegates()
        DispatchQueue.main.async { [weak uiView] in
            uiView?.disableScopedListDropDelegates()
        }
    }

    static func dismantleUIView(_ uiView: PassthroughAnchorView, coordinator: ()) {
        uiView.invalidateObservations()
    }

    final class PassthroughAnchorView: UIView {
        private struct ObservationEntry {
            weak var collectionView: UICollectionView?
            let token: NSKeyValueObservation
        }

        private var observations: [ObjectIdentifier: ObservationEntry] = [:]

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                invalidateObservations()
                return
            }
            disableScopedListDropDelegates()
            DispatchQueue.main.async { [weak self] in
                self?.disableScopedListDropDelegates()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            disableScopedListDropDelegates()
        }

        func invalidateObservations() {
            for entry in observations.values {
                entry.token.invalidate()
            }
            observations.removeAll()
        }

        func disableScopedListDropDelegates() {
            guard window != nil else { return }
            pruneDeadObservations()
            for collectionView in findScopedCollectionViews() {
                if collectionView.dropDelegate != nil {
                    collectionView.dropDelegate = nil
                }
                observeIfNeeded(collectionView)
            }
        }

        private func observeIfNeeded(_ collectionView: UICollectionView) {
            let identifier = ObjectIdentifier(collectionView)
            if observations[identifier]?.collectionView === collectionView {
                return
            }
            observations[identifier]?.token.invalidate()
            let token = collectionView.observe(\.dropDelegate, options: [.new]) { [weak collectionView] _, _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        guard let collectionView, collectionView.dropDelegate != nil else { return }
                        collectionView.dropDelegate = nil
                    }
                } else {
                    Task { @MainActor [weak collectionView] in
                        guard let collectionView, collectionView.dropDelegate != nil else { return }
                        collectionView.dropDelegate = nil
                    }
                }
            }
            observations[identifier] = ObservationEntry(collectionView: collectionView, token: token)
        }

        private func pruneDeadObservations() {
            observations = observations.filter { _, entry in
                if entry.collectionView == nil {
                    entry.token.invalidate()
                    return false
                }
                return true
            }
        }

        private func findScopedCollectionViews() -> [UICollectionView] {
            var candidate: UIView? = superview
            while let view = candidate {
                if view is UIWindow { break }
                if let controller = view.next as? UIViewController,
                   controller is UINavigationController || controller is UITabBarController {
                    break
                }
                let found = Self.descendantCollectionViews(in: view)
                if !found.isEmpty {
                    return found
                }
                if view.next is UIViewController {
                    break
                }
                candidate = view.superview
            }
            return []
        }

        private static func descendantCollectionViews(in root: UIView) -> [UICollectionView] {
            var result: [UICollectionView] = []
            if let collectionView = root as? UICollectionView {
                result.append(collectionView)
            }
            for subview in root.subviews {
                result.append(contentsOf: descendantCollectionViews(in: subview))
            }
            return result
        }
    }
}

private extension UIView {
    var nearestEnclosingViewController: UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController {
                return controller
            }
            responder = current.next
        }
        return nil
    }
}
#endif
