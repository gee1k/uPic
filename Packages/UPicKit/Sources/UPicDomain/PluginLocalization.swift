import Foundation
import UPicLocalization

extension PluginPackage {
    /// Returns a display-only manifest in the host language. The original manifest remains
    /// unchanged for hashing, permissions, execution, persistence and upgrade review.
    /// Missing keys fall back independently to the declared default catalog, then inline copy.
    /// Text is literal: percent signs and braces never execute format interpolation.
    public func localizedManifest(preferredLanguages: [String] = [L10n.language]) -> PluginManifest {
        let catalogs = Dictionary(localizationCatalogs.map { ($0.key.lowercased(), $0.value) },
                                  uniquingKeysWith: { first, _ in first })
        var candidates: [String] = []
        for language in preferredLanguages {
            candidates += Self.languageCandidates(language)
        }
        if let fallback = manifest.defaultLocale { candidates += Self.languageCandidates(fallback) }
        var seen = Set<String>()
        let ordered = candidates.filter { seen.insert($0).inserted }.compactMap { catalogs[$0] }
        func text(_ key: String, fallback: String?) -> String? {
            for catalog in ordered { if let value = catalog[key] { return value } }
            return fallback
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
                PluginField.Option(value: option.value,
                    label: text("\(prefix).options.\(option.value).label", fallback: option.label) ?? option.label)
            }
            return field
        }
        return result
    }

    /// Regional English falls back to English. Chinese regional tags use the corresponding
    /// script before generic Chinese, so Traditional Chinese never selects a Simplified catalog
    /// merely because both start with zh. The explicitly declared default is still a fallback.
    private static func languageCandidates(_ language: String) -> [String] {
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
        for count in stride(from: parts.count, through: 1, by: -1) {
            result.append(parts.prefix(count).joined(separator: "-"))
        }
        return result
    }
}
