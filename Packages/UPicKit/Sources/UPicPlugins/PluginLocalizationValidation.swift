import Foundation
import UPicDomain
import UPicLocalization

/// Validates only package-owned display data; it never changes the execution manifest.
enum PluginLocalizationValidation {
    static func declarations(_ manifest: PluginManifest) throws {
        if let locale = manifest.defaultLocale, !validLocale(locale) { throw invalidDeclarations }
        let paths = manifest.localizations ?? [:]
        guard paths.count <= 16,
              Set(paths.keys.map { $0.lowercased() }).count == paths.count,
              Set(paths.values.map { $0.lowercased() }).count == paths.count else { throw invalidDeclarations }
        if !paths.isEmpty {
            guard manifest.defaultLocale != nil, manifest.sdkVersion == 2,
                  manifest.requiredCapabilities?.contains("metadata.localization") == true else { throw invalidDeclarations }
        }
        for (locale, path) in paths {
            guard validLocale(locale), path.range(of: "^locales/[A-Za-z0-9][A-Za-z0-9._-]*\\.json$",
                                                   options: .regularExpression) != nil else { throw invalidDeclarations }
            try PackageValidation.path(path)
        }
    }

    /// Decodes all declared catalogs during package validation, before installation or UI use.
    /// A missing, malformed or unknown-key catalog rejects the whole package, avoiding silent
    /// untranslated fields caused by typos and preventing language data from overriding values.
    static func catalogs(manifest: PluginManifest, files: [String: Data]) throws -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        var limits: [String: (count: Int, required: Bool)] = [
            "plugin.name": (100, true), "plugin.description": (4000, false)
        ]
        for field in manifest.fields {
            let prefix = "fields.\(field.id)"
            limits["\(prefix).label"] = (100, true)
            limits["\(prefix).help"] = (4000, false)
            limits["\(prefix).placeholder"] = (1000, false)
            for option in field.options ?? [] { limits["\(prefix).options.\(option.value).label"] = (100, true) }
        }
        for (locale, path) in manifest.localizations ?? [:] {
            guard let data = files[path], data.count <= 256 * 1024,
                  String(data: data, encoding: .utf8) != nil,
                  let catalog = try? JSONDecoder().decode([String: String].self, from: data) else {
                throw PluginFailure.invalidPackage(L10n.tr("插件语言文件缺失或无法解析"))
            }
            for (key, text) in catalog {
                guard let limit = limits[key], text.unicodeScalars.count <= limit.count,
                      !limit.required || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PluginFailure.invalidPackage(L10n.tr("插件语言文件包含无效的显示字段"))
                }
            }
            result[locale] = catalog
        }
        return result
    }

    private static func validLocale(_ locale: String) -> Bool {
        locale.utf8.count <= 63 && locale.range(of: "^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$",
                                               options: .regularExpression) == (locale.startIndex..<locale.endIndex)
    }
    private static var invalidDeclarations: PluginFailure {
        .invalidPackage(L10n.tr("插件语言声明无效，语言资源需要协议 2 和 metadata.localization 能力"))
    }
}
