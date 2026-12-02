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
            case .success(let model): RootView(model: model)
            case .failure(let error): LibraryStartupFailureView(error: error)
            }
        }.onChange(of: scenePhase) { _, value in
            if value == .active { Task { await AppEnvironment.model?.prepareAutomaticSync() } }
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
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        let continued = ContinuedUploadSession.shared
        do { try continued.register(for: "com.svend.uPic.ios.upload") }
        catch { AppEnvironment.model?.uploadNotice = error.localizedDescription }
        AppEnvironment.model?.prepareContinuedUpload = { [weak self] ids, generation in
            guard let self, !ids.isEmpty,
                  AppEnvironment.model?.snapshotGeneration == generation else { return }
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
            guard let self, let scope = self.continuedScope, continued.isActive else { return }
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
        Task { await AppEnvironment.model?.start() }
        return true
    }
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void) {
        // NSPersistentCloudKitContainer owns import scheduling. Refresh only the
        // locally available state; receipt of a push does not prove new data.
        Task { @MainActor in await AppEnvironment.model?.refresh(); completion(.noData) }
    }
}
