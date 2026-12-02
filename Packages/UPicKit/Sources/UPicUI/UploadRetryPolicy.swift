import UPicLocalization
import UPicDomain

/// Explains which saved inputs a retry will use. Credentials and configuration
/// are byte-sensitive: Swift's Unicode-normalizing String equality is unsuitable.
enum UploadRetryPolicy {
    static func notice(for job: UploadJob, currentTarget: Destination?, activePluginVersion: String?) -> String? {
        guard job.state == .failed || job.state == .cancelled || job.state == .uncertain else { return nil }
        guard let currentTarget else { return L10n.tr("原上传目标已删除，重试仍使用原配置。") }
        let sameConfiguration = currentTarget.configuration.count == job.destination.configuration.count
            && currentTarget.configuration.allSatisfy { key, value in
                job.destination.configuration[key].map { value.utf8.elementsEqual($0.utf8) } ?? false
            }
        if !sameConfiguration || currentTarget.imageOptions != job.destination.imageOptions
            || currentTarget.fileSaveOptions != job.destination.fileSaveOptions
            || currentTarget.pluginID != job.destination.pluginID {
            return L10n.tr("配置已修改，重试仍使用入队时的配置。")
        }
        if let activePluginVersion, activePluginVersion != job.pluginVersion {
            return L10n.tr("插件已更新，重试仍使用入队时的版本。")
        }
        return nil
    }
}
