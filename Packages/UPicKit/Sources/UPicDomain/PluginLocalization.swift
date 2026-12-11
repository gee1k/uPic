import Foundation
import UPicLocalization

extension PluginPackage {
    /// Returns a display-only manifest in the host language. The original manifest remains
    /// unchanged for hashing, permissions, execution, persistence and upgrade review.
    /// Missing keys fall back independently to the declared default catalog, then inline copy.
    /// Text is literal: percent signs and braces never execute format interpolation.
    public func localizedManifest(preferredLanguages: [String] = [L10n.language]) -> PluginManifest {
        guard !localizationCatalogs.isEmpty else { return manifest }

        let cacheKey = PluginLocalizationCache.ManifestKey(
            pluginID: manifest.id,
            version: manifest.version,
            directoryPath: directory.path,
            preferredLanguages: preferredLanguages
        )
        if let cached = PluginLocalizationCache.shared.lookupManifest(
            for: cacheKey,
            sourceManifest: manifest,
            sourceCatalogs: localizationCatalogs
        ) {
            return cached
        }

        var ordered: [[String: String]] = []
        var seenCandidates: [String] = []
        seenCandidates.reserveCapacity(6)

        func collect(_ language: String) {
            for candidate in PluginLocalizationCache.shared.languageCandidates(for: language) {
                if !seenCandidates.contains(candidate) {
                    seenCandidates.append(candidate)
                    if let catalog = Self.matchCatalog(for: candidate, in: localizationCatalogs) {
                        ordered.append(catalog)
                    }
                }
            }
        }

        for language in preferredLanguages {
            collect(language)
        }
        if let fallback = manifest.defaultLocale {
            collect(fallback)
        }

        let localized: PluginManifest
        if ordered.isEmpty {
            localized = manifest
        } else {
            func text(_ key: String, fallback: String?) -> String? {
                for catalog in ordered {
                    if let value = catalog[key] { return value }
                }
                return fallback
            }
            func localizeComposer(_ original: PluginEndpointComposer, prefix: String) -> PluginEndpointComposer {
                var composer = original
                composer.parts = original.parts?.map { originalPart in
                    var part = originalPart
                    let partPrefix = "\(prefix).parts.\(part.id)"
                    part.label = text("\(partPrefix).label", fallback: originalPart.label) ?? originalPart.label
                    part.help = text("\(partPrefix).help", fallback: originalPart.help)
                    part.placeholder = text("\(partPrefix).placeholder", fallback: originalPart.placeholder)
                    part.options = originalPart.options?.map { option in
                        PluginField.Option(
                            value: option.value,
                            label: text("\(partPrefix).options.\(option.value).label", fallback: option.label) ?? option.label
                        )
                    }
                    return part
                }
                return composer
            }
            var result = manifest
            result.name = text("plugin.name", fallback: manifest.name) ?? manifest.name
            result.description = text("plugin.description", fallback: manifest.description) ?? manifest.description
            result.fields = manifest.fields.map { original in
                var field = original
                let prefix = "fields.\(field.id)"
                field.label = text("\(prefix).label", fallback: original.label) ?? original.label
                field.help = text("\(prefix).help", fallback: original.help)
                field.placeholder = text("\(prefix).placeholder", fallback: original.placeholder)
                field.options = original.options?.map { option in
                    PluginField.Option(
                        value: option.value,
                        label: text("\(prefix).options.\(option.value).label", fallback: option.label) ?? option.label
                    )
                }
                return field
            }
            if let originalComposer = manifest.endpointComposer {
                result.endpointComposer = localizeComposer(originalComposer, prefix: "endpointComposer")
            }
            result.presets = manifest.presets?.map { originalPreset in
                var preset = originalPreset
                let presetPrefix = "presets.\(preset.id)"
                preset.name = text("\(presetPrefix).name", fallback: originalPreset.name) ?? originalPreset.name
                preset.subtitle = text("\(presetPrefix).subtitle", fallback: originalPreset.subtitle)
                if let overrides = originalPreset.fieldOverrides {
                    var localizedOverrides: [String: PluginPreset.FieldOverride] = [:]
                    localizedOverrides.reserveCapacity(overrides.count)
                    for (fieldID, originalOverride) in overrides {
                        var override = originalOverride
                        let fieldPrefix = "\(presetPrefix).fields.\(fieldID)"
                        override.label = text("\(fieldPrefix).label", fallback: originalOverride.label)
                        override.help = text("\(fieldPrefix).help", fallback: originalOverride.help)
                        override.placeholder = text("\(fieldPrefix).placeholder", fallback: originalOverride.placeholder)
                        override.options = originalOverride.options?.map { option in
                            PluginField.Option(
                                value: option.value,
                                label: text("\(fieldPrefix).options.\(option.value).label", fallback: option.label) ?? option.label
                            )
                        }
                        localizedOverrides[fieldID] = override
                    }
                    preset.fieldOverrides = localizedOverrides
                }
                if let originalPresetComposer = originalPreset.endpointComposer {
                    preset.endpointComposer = localizeComposer(originalPresetComposer, prefix: "\(presetPrefix).endpointComposer")
                }
                return preset
            }
            localized = result
        }

        PluginLocalizationCache.shared.storeManifest(
            localized,
            for: cacheKey,
            sourceManifest: manifest,
            sourceCatalogs: localizationCatalogs
        )
        return localized
    }

    private static func matchCatalog(for lowercasedCandidate: String,
                                     in catalogs: [String: [String: String]]) -> [String: String]? {
        if let exact = catalogs[lowercasedCandidate] { return exact }
        for (key, value) in catalogs where asciiCaseInsensitiveEquals(key, lowercasedCandidate) {
            return value
        }
        return nil
    }

    private static func asciiCaseInsensitiveEquals(_ raw: String, _ lowercased: String) -> Bool {
        let lhs = raw.utf8
        let rhs = lowercased.utf8
        guard lhs.count == rhs.count else { return false }
        var lhsIndex = lhs.startIndex
        var rhsIndex = rhs.startIndex
        while lhsIndex < lhs.endIndex {
            let a = lhs[lhsIndex]
            let b = rhs[rhsIndex]
            if a >= 128 || b >= 128 {
                return raw.lowercased() == lowercased
            }
            let normalizedA = (a >= 65 && a <= 90) ? (a &+ 32) : a
            if normalizedA != b { return false }
            lhs.formIndex(after: &lhsIndex)
            rhs.formIndex(after: &rhsIndex)
        }
        return true
    }

    /// Regional English falls back to English. Chinese regional tags use the corresponding
    /// script before generic Chinese, so Traditional Chinese never selects a Simplified catalog
    /// merely because both start with zh. The explicitly declared default is still a fallback.
    fileprivate static func computeLanguageCandidates(_ language: String) -> [String] {
        let tag = language.replacingOccurrences(of: "_", with: "-").lowercased()
        let parts = tag.split(separator: "-").map(String.init)
        guard let base = parts.first, !base.isEmpty else { return [] }
        if base == "zh" {
            let script = parts.first { $0 == "hans" || $0 == "hant" }
                ?? (parts.contains { ["tw", "hk", "mo"].contains($0) } ? "hant" :
                    parts.contains { ["cn", "sg"].contains($0) } ? "hans" : nil)
            return [tag] + (script.map { ["zh-\($0)"] } ?? []) + ["zh"]
        }
        var result: [String] = []
        result.reserveCapacity(parts.count)
        for count in stride(from: parts.count, through: 1, by: -1) {
            result.append(parts.prefix(count).joined(separator: "-"))
        }
        return result
    }
}

private final class PluginLocalizationCache: @unchecked Sendable {
    struct ManifestKey: Hashable, Sendable {
        let pluginID: String
        let version: String
        let directoryPath: String
        let preferredLanguages: [String]
    }

    private struct CachedEntry {
        let sourceManifest: PluginManifest
        let sourceCatalogs: [String: [String: String]]
        let localized: PluginManifest
    }

    static let shared = PluginLocalizationCache()
    private static let maximumManifestEntries = 128
    private static let maximumLanguageEntries = 64

    private let lock = NSLock()
    private var languageCache: [String: [String]] = [:]
    private var manifestCache: [ManifestKey: CachedEntry] = [:]

    private init() {}

    func languageCandidates(for language: String) -> [String] {
        if let cached = lock.withLock({ languageCache[language] }) {
            return cached
        }
        let computed = PluginPackage.computeLanguageCandidates(language)
        lock.withLock {
            if languageCache.count >= Self.maximumLanguageEntries {
                languageCache.removeAll(keepingCapacity: true)
            }
            languageCache[language] = computed
        }
        return computed
    }

    func lookupManifest(for key: ManifestKey,
                        sourceManifest: PluginManifest,
                        sourceCatalogs: [String: [String: String]]) -> PluginManifest? {
        lock.withLock {
            guard let entry = manifestCache[key],
                  entry.sourceManifest == sourceManifest,
                  entry.sourceCatalogs == sourceCatalogs else { return nil }
            return entry.localized
        }
    }

    func storeManifest(_ localized: PluginManifest,
                       for key: ManifestKey,
                       sourceManifest: PluginManifest,
                       sourceCatalogs: [String: [String: String]]) {
        lock.withLock {
            if manifestCache.count >= Self.maximumManifestEntries, manifestCache[key] == nil {
                manifestCache.removeAll(keepingCapacity: true)
            }
            manifestCache[key] = CachedEntry(
                sourceManifest: sourceManifest,
                sourceCatalogs: sourceCatalogs,
                localized: localized
            )
        }
    }
}
