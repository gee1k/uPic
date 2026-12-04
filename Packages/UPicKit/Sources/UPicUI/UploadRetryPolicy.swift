import UPicLocalization
import UPicDomain

/// Explains which saved inputs a retry will use. Credentials and configuration
/// are byte-sensitive: Swift's Unicode-normalizing String equality is unsuitable.
enum UploadRetryPolicy {
    enum ChangeReason: Equatable {
        case targetDeleted
        case configurationChanged
        case pluginUpdated
    }

    static func changeReason(for job: UploadJob, currentTarget: Destination?, activePluginVersion: String?) -> ChangeReason? {
        guard job.state == .failed || job.state == .cancelled || job.state == .uncertain else { return nil }
        guard let currentTarget else { return .targetDeleted }
        let sameConfiguration = currentTarget.configuration.count == job.destination.configuration.count
            && currentTarget.configuration.allSatisfy { key, value in
                job.destination.configuration[key].map { value.utf8.elementsEqual($0.utf8) } ?? false
            }
        if !sameConfiguration || currentTarget.imageOptions != job.destination.imageOptions
            || currentTarget.fileSaveOptions != job.destination.fileSaveOptions
            || currentTarget.pluginID != job.destination.pluginID
            || !currentTarget.urlSuffix.utf8.elementsEqual(job.destination.urlSuffix.utf8) {
            return .configurationChanged
        }
        if let activePluginVersion, activePluginVersion != job.pluginVersion {
            return .pluginUpdated
        }
        return nil
    }

    static func canRetryWithCurrentTarget(for job: UploadJob, currentTarget: Destination?,
                                          currentTargetState: ConfigurationState?,
                                          activePluginVersion: String?) -> Bool {
        guard currentTarget != nil, currentTargetState == .ready else { return false }
        return changeReason(for: job, currentTarget: currentTarget, activePluginVersion: activePluginVersion) != nil
    }

    static func notice(for job: UploadJob, currentTarget: Destination?, activePluginVersion: String?,
                       currentTargetReady: Bool = false) -> String? {
        guard let reason = changeReason(for: job, currentTarget: currentTarget, activePluginVersion: activePluginVersion) else {
            return nil
        }
        switch reason {
        case .targetDeleted:
            return L10n.tr("原上传目标已删除，重试仍使用原配置。")
        case .configurationChanged:
            return currentTargetReady
                ? L10n.tr("配置已修改，重试时可选择使用新配置或原配置。")
                : L10n.tr("配置已修改，重试仍使用入队时的配置。")
        case .pluginUpdated:
            return currentTargetReady
                ? L10n.tr("插件已更新，重试时可选择使用新版本或原版本。")
                : L10n.tr("插件已更新，重试仍使用入队时的版本。")
        }
    }
}
