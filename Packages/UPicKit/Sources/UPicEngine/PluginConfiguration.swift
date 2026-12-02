import UPicLocalization
import Foundation
import UPicDomain

/// Preserve the complete destination in persistence and job snapshots. Only the
/// execution boundary splits its fields into the plugin SDK's two dictionaries.
struct PluginConfiguration: Sendable {
    let values: [String: String]
    let secrets: [String: String]

    init(_ configuration: [String: String], manifest: PluginManifest, displayManifest: PluginManifest? = nil) throws {
        let secretKeys = Set(manifest.fields.filter { $0.type == .secret }.map(\.id))
        var values = configuration.filter { !secretKeys.contains($0.key) }
        let secrets = configuration.filter { secretKeys.contains($0.key) }
        for field in manifest.fields {
            if field.type != .secret, values[field.id] == nil { values[field.id] = field.defaultValue }
            let value = field.type == .secret ? secrets[field.id] : values[field.id]
            if field.required && (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let label = displayManifest?.fields.first { $0.id == field.id }?.label ?? field.label
                throw UPicError.message(L10n.tr("请在存储服务配置中填写：\(label)"))
            }
        }
        self.values = values
        self.secrets = secrets
    }
}
