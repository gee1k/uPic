import UPicLocalization
import SwiftUI
import UIKit
import UPicUI
import UPicEngine

@main struct UPicIOSApp: App {
    @UIApplicationDelegateAdaptor(IOSAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            switch AppEnvironment.launch {
            case .success(let model):
                IOSAppRootContainer(model: model)
            case .failure(let error):
                LibraryStartupFailureView(error: error)
            }
        }.onChange(of: scenePhase) { _, value in
            switch value {
            case .active:
                delegate.cancelBackgroundDrain()
                AppEnvironment.model?.setForegroundActive(true)
                if let model = AppEnvironment.model {
                    delegate.beginForegroundActivation(model: model)
                }
            case .inactive:
                AppEnvironment.model?.setForegroundActive(false)
            case .background:
                AppEnvironment.model?.setForegroundActive(false)
                if let model = AppEnvironment.model {
                    delegate.beginBackgroundDrain(model: model)
                }
            @unknown default:
                break
            }
        }
    }
}

private struct IOSAppRootContainer: View {
    let model: AppModel

    var body: some View {
        RootView(model: model)
            .onOpenURL { url in
                if url.isFileURL {
                    _ = model.requestExternalOpen([url])
                } else {
                    UPicIOSQuickActions.handle(url: url, model: model)
                }
            }
            .onChange(of: model.records) { _, _ in
                UPicWidgetSnapshotPublisher.shared.publish(from: model)
            }
            .onChange(of: model.destinations) { _, _ in
                UPicWidgetSnapshotPublisher.shared.publish(from: model)
            }
            .onChange(of: model.snapshot.preferences) { _, _ in
                UPicWidgetSnapshotPublisher.shared.publish(from: model)
            }
            .onChange(of: model.snapshotGeneration) { _, _ in
                UPicWidgetSnapshotPublisher.shared.publish(from: model, force: true)
            }
            .onChange(of: model.jobs) { _, _ in
                UPicUploadActivityManager.shared.observe(
                    jobs: model.snapshot.jobs,
                    generation: model.snapshotGeneration,
                    destinations: model.destinations
                )
            }
    }
}

@MainActor final class IOSAppDelegate: NSObject, UIApplicationDelegate {
    @MainActor private final class ContinuedScope {
        let token = UUID()
        let generation: UUID
        var jobIDs: Set<UUID>
        init(ids: [UUID], generation: UUID) { jobIDs = Set(ids); self.generation = generation }
    }
    private var continuedScope: ContinuedScope?
    private var foregroundActivationTask: Task<Void, Never>?
    private var backgroundDrainTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    func beginForegroundActivation(model: AppModel) {
        foregroundActivationTask?.cancel()
        foregroundActivationTask = Task { @MainActor [weak self] in
            await model.prepareAutomaticSync()
            guard !Task.isCancelled else { return }
            UPicWidgetSnapshotPublisher.shared.publish(from: model)
            self?.foregroundActivationTask = nil
        }
    }

    func cancelBackgroundDrain() {
        backgroundDrainTask?.cancel()
        backgroundDrainTask = nil
        endBackgroundDrainTask()
    }

    func beginBackgroundDrain(model: AppModel) {
        foregroundActivationTask?.cancel()
        foregroundActivationTask = nil
        cancelBackgroundDrain()
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "uPic Background Drain") { [weak self] in
            Task { @MainActor in
                model.cancelActiveRefresh()
                self?.backgroundDrainTask?.cancel()
                self?.backgroundDrainTask = nil
                UPicWidgetSnapshotPublisher.shared.cancelPending()
                self?.endBackgroundDrainTask()
            }
        }
        backgroundTaskID = taskID
        backgroundDrainTask = Task { @MainActor [weak self] in
            await model.drainActiveRefresh()
            if !Task.isCancelled {
                await UPicWidgetSnapshotPublisher.shared.publishAndWait(from: model, force: true)
            }
            self?.backgroundDrainTask = nil
            self?.endBackgroundDrainTask()
        }
    }

    private func endBackgroundDrainTask() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        UPicUploadActivityManager.shared.cleanupStaleActivities()
        let continued = ContinuedUploadSession.shared
        do { try continued.register(for: "com.svend.uPic.ios.upload") }
        catch { AppEnvironment.model?.uploadNotice = error.localizedDescription }
        AppEnvironment.model?.prepareContinuedUpload = { [weak self] ids, generation in
            guard let self, !ids.isEmpty,
                  let model = AppEnvironment.model,
                  model.snapshotGeneration == generation else { return }
            UPicUploadActivityManager.shared.beginTracking(
                ids: ids,
                generation: generation,
                jobs: model.snapshot.jobs,
                destinations: model.destinations
            )
            if let scope = self.continuedScope, continued.isActive, scope.generation == generation {
                scope.jobIDs.formUnion(ids)
                return
            }
            if self.continuedScope?.generation != generation, continued.isActive {
                continued.finish(success: false)
                self.continuedScope = nil
            }
            let scope = ContinuedScope(ids: ids, generation: generation)
            do {
                try continued.begin(title: L10n.tr("uPic 正在上传"), count: ids.count) { [weak self, scope] in
                    // Capture this scope, not mutable IDs belonging to a later
                    // account or continued-processing request. Same-generation
                    // admissions may join it until its runtime expires.
                    guard self?.continuedScope?.token == scope.token else { return }
                    await AppEnvironment.model?.uploader.stopForExpiration(ids: scope.jobIDs,
                                                                         expectedGeneration: scope.generation)
                    await AppEnvironment.model?.refresh()
                    guard self?.continuedScope?.token == scope.token else { return }
                    self?.continuedScope = nil
                    if AppEnvironment.model?.snapshotGeneration == scope.generation {
                        AppEnvironment.model?.uploadNotice = L10n.tr("系统已停止后台运行，请检查任务状态后继续。")
                    }
                }
                self.continuedScope = scope
            } catch { AppEnvironment.model?.uploadNotice = error.localizedDescription }
        }
        AppEnvironment.model?.updateContinuedUpload = { [weak self] jobs in
            guard let self else { return }
            if let model = AppEnvironment.model {
                UPicUploadActivityManager.shared.observe(
                    jobs: jobs,
                    generation: model.snapshotGeneration,
                    destinations: model.destinations
                )
                UPicWidgetSnapshotPublisher.shared.publish(from: model)
            }
            guard let scope = self.continuedScope, continued.isActive else { return }
            guard AppEnvironment.model?.snapshotGeneration == scope.generation else {
                self.continuedScope = nil
                continued.finish(success: false)
                return
            }
            let tracked = jobs.filter { scope.jobIDs.contains($0.id) }
            if tracked.allSatisfy(\.state.isTerminal) {
                self.continuedScope = nil
                continued.finish(success: tracked.count == scope.jobIDs.count && tracked.allSatisfy { $0.state == .succeeded })
            } else { continued.update(completed: tracked.reduce(0) { $0 + ($1.state.isTerminal ? 1 : $1.progress) }, total: Double(scope.jobIDs.count)) }
        }
        Task {
            AppEnvironment.model?.setForegroundActive(application.applicationState != .background)
            await AppEnvironment.model?.start()
            if let model = AppEnvironment.model, application.applicationState != .background {
                UPicWidgetSnapshotPublisher.shared.publish(from: model)
            }
        }
        return true
    }
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void) {
        // NSPersistentCloudKitContainer owns import scheduling. Refresh only the
        // locally available state; receipt of a push does not prove new data.
        Task { @MainActor in
            if let model = AppEnvironment.model {
                await model.refresh(includePlugins: false)
                await UPicWidgetSnapshotPublisher.shared.publishAndWait(from: model)
            }
            completion(.noData)
        }
    }
}
