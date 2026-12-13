import Foundation
import UPicLocalization

/// Pure declarative engine for `PluginEndpointComposer` and `PluginPreset` resolution.
/// Handles template parsing, composition, reverse decomposition of existing endpoints,
/// and strict host/placeholder validation with zero provider-specific branching.
public enum PluginEndpointComposerEngine {
    public struct ValidationError: Error, Equatable, Sendable {
        public let fieldID: String
        public let message: String
        public init(fieldID: String, message: String) {
            self.fieldID = fieldID
            self.message = message
        }
    }

    public struct DecomposedEndpoint: Equatable, Sendable {
        /// Values extracted for virtual composer parts (keyed by `Part.id`).
        public let partValues: [String: String]
        /// Values extracted for real manifest fields referenced by the template.
        public let fieldValues: [String: String]
        public init(partValues: [String: String], fieldValues: [String: String]) {
            self.partValues = partValues
            self.fieldValues = fieldValues
        }
    }

    public enum TemplateSegment: Equatable, Sendable {
        case literal(String)
        case placeholder(String)
    }

    /// Parses an HTTPS template such as `"https://{bucket}.oss-{region}.aliyuncs.com"`
    /// into literal and `{placeholder}` segments. Returns `nil` if braces are malformed.
    public static func parseTemplate(_ template: String) -> [TemplateSegment]? {
        guard !template.isEmpty, template.utf8.count <= 512,
              !template.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
              !template.contains("?"), !template.contains("#"), !template.contains("@") else {
            return nil
        }
        var segments: [TemplateSegment] = []
        var literal = ""
        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            if ch == "{" {
                if !literal.isEmpty {
                    segments.append(.literal(literal))
                    literal = ""
                }
                let nameStart = template.index(after: index)
                guard let close = template[nameStart...].firstIndex(of: "}") else { return nil }
                let name = String(template[nameStart..<close])
                guard name.range(of: "^[A-Za-z][A-Za-z0-9_]{0,63}$", options: .regularExpression) != nil else {
                    return nil
                }
                segments.append(.placeholder(name))
                index = template.index(after: close)
            } else if ch == "}" {
                return nil
            } else {
                literal.append(ch)
                index = template.index(after: index)
            }
        }
        if !literal.isEmpty { segments.append(.literal(literal)) }
        guard case .literal(let first) = segments.first,
              first.lowercased().hasPrefix("https://") else {
            return nil
        }
        return segments
    }

    /// Extracts ordered unique placeholder IDs from a valid template.
    public static func placeholderIDs(in template: String) -> [String]? {
        guard let segments = parseTemplate(template) else { return nil }
        var seen = Set<String>()
        var ids: [String] = []
        for segment in segments {
            if case .placeholder(let id) = segment, seen.insert(id).inserted {
                ids.append(id)
            }
        }
        return ids
    }

    /// Returns the effective fields for a manifest after applying an optional preset's overrides.
    public static func effectiveFields(for manifest: PluginManifest, preset: PluginPreset?) -> [PluginField] {
        guard let overrides = preset?.fieldOverrides, !overrides.isEmpty else { return manifest.fields }
        return manifest.fields.map { field in
            guard let override = overrides[field.id] else { return field }
            var merged = field
            if let label = override.label { merged.label = label }
            if let placeholder = override.placeholder { merged.placeholder = placeholder }
            if let help = override.help { merged.help = help }
            if let defaultValue = override.defaultValue { merged.defaultValue = defaultValue }
            if let options = override.options { merged.options = options }
            return merged
        }
    }

    /// Effective composer for a manifest + selected preset (preset wins over manifest-level).
    public static func effectiveComposer(for manifest: PluginManifest, preset: PluginPreset?) -> PluginEndpointComposer? {
        preset?.endpointComposer ?? manifest.endpointComposer
    }

    /// Checks whether a field should be hidden by the active preset's `hiddenWhenDefault`.
    public static func isFieldHiddenByPreset(
        _ field: PluginField,
        preset: PluginPreset?,
        values: [String: String]
    ) -> Bool {
        guard let override = preset?.fieldOverrides?[field.id], override.hiddenWhenDefault == true else {
            return false
        }
        guard let expected = override.defaultValue ?? field.defaultValue, !expected.isEmpty else {
            return false
        }
        let current = values[field.id]
        if current == expected { return true }
        return !field.required && (current == nil || current?.isEmpty == true)
    }

    /// Composes the concrete target endpoint URL for preview (returns `nil` while incomplete/invalid).
    public static func previewURL(
        composer: PluginEndpointComposer,
        partValues: [String: String],
        fieldValues: [String: String],
        allowInsecureHTTP: Bool = false
    ) -> String? {
        try? compose(
            composer: composer,
            partValues: partValues,
            fieldValues: fieldValues,
            allowInsecureHTTP: allowInsecureHTTP
        )
    }

    /// Validates inputs and composes the final URL written into `composer.targetField`.
    public static func compose(
        composer: PluginEndpointComposer,
        partValues: [String: String],
        fieldValues: [String: String],
        allowInsecureHTTP: Bool = false
    ) throws -> String {
        switch composer.mode {
        case .appendPath:
            guard let parts = composer.parts, parts.count == 2 else {
                throw ValidationError(fieldID: composer.targetField, message: L10n.tr("请填写有效的地址。"))
            }
            let basePart = parts[0]
            let segmentPart = parts[1]
            let rawBase = (partValues[basePart.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let baseURL = try validateBaseURL(rawBase, part: basePart, allowInsecureHTTP: allowInsecureHTTP)
            let rawSegment = (partValues[segmentPart.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let segment = try validateValue(rawSegment, id: segmentPart.id, label: segmentPart.label, pattern: segmentPart.pattern)
            return baseURL.appendingPathComponent(segment).absoluteString

        case .template:
            guard let baseTemplate = composer.template else {
                throw ValidationError(fieldID: composer.targetField, message: L10n.tr("请填写有效的地址。"))
            }
            let partsByID = Dictionary(uniqueKeysWithValues: (composer.parts ?? []).map { ($0.id, $0) })
            let requiredIDs = placeholderIDs(in: baseTemplate) ?? []
            var resolved: [String: String] = [:]
            for id in requiredIDs {
                let part = partsByID[id]
                let raw = (part != nil ? partValues[id] : fieldValues[id]) ?? ""
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let inferredPattern: PluginEndpointComposer.PartPattern? = part?.pattern
                    ?? (id == "bucket" ? .bucket : id == "region" ? .region : nil)
                let label = part?.label ?? id
                let normalized = try validateValue(trimmed, id: id, label: label, pattern: inferredPattern)
                resolved[id] = normalized
            }
            let selectedTemplate = selectTemplate(composer: composer, values: resolved)
            guard let segments = parseTemplate(selectedTemplate) else {
                throw ValidationError(fieldID: composer.targetField, message: L10n.tr("请填写有效的地址。"))
            }
            var built = ""
            for segment in segments {
                switch segment {
                case .literal(let text):
                    built += text
                case .placeholder(let id):
                    built += resolved[id] ?? ""
                }
            }
            guard let url = URL(string: built),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                throw ValidationError(fieldID: composer.targetField, message: L10n.tr("请填写有效的地址。"))
            }
            return url.absoluteString
        }
    }

    /// Attempts to reverse-parse an existing endpoint URL back into composer parts and fields.
    /// Returns `nil` when the endpoint does not match (caller should show the raw endpoint field).
    public static func decompose(
        endpoint: String,
        composer: PluginEndpointComposer,
        existingFieldValues: [String: String] = [:]
    ) -> DecomposedEndpoint? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch composer.mode {
        case .appendPath:
            guard let parts = composer.parts, parts.count == 2,
                  var components = URLComponents(string: trimmed),
                  let url = components.url,
                  url.pathComponents.filter({ $0 != "/" }).count == 1,
                  components.query == nil, components.fragment == nil else {
                return nil
            }
            let segment = url.lastPathComponent
            components.path = ""
            guard let base = components.string, !base.isEmpty else { return nil }
            return DecomposedEndpoint(
                partValues: [parts[0].id: base, parts[1].id: segment],
                fieldValues: [:]
            )

        case .template:
            guard let baseTemplate = composer.template else { return nil }
            let normalizedEndpoint = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
            let partsByID = Dictionary(uniqueKeysWithValues: (composer.parts ?? []).map { ($0.id, $0) })

            // Check explicit templateRules first (most specific, e.g. equals: "z0" or prefix: "cn-").
            for rule in composer.templateRules ?? [] {
                if let matched = matchTemplate(rule.template, against: normalizedEndpoint, partsByID: partsByID) {
                    var values = matched
                    if let exact = rule.equals, values[rule.field] == nil {
                        values[rule.field] = exact
                    }
                    guard ruleMatches(rule, values: values),
                          existingValuesAgree(matched: values, existing: existingFieldValues, partsByID: partsByID) else {
                        continue
                    }
                    return splitResult(values: values, partsByID: partsByID)
                }
            }

            // Fall back to base template (only when no earlier rule would override the matched values).
            if let matched = matchTemplate(baseTemplate, against: normalizedEndpoint, partsByID: partsByID),
               selectTemplate(composer: composer, values: matched) == baseTemplate,
               existingValuesAgree(matched: matched, existing: existingFieldValues, partsByID: partsByID) {
                return splitResult(values: matched, partsByID: partsByID)
            }
            return nil
        }
    }

    private static func selectTemplate(composer: PluginEndpointComposer, values: [String: String]) -> String {
        for rule in composer.templateRules ?? [] where ruleMatches(rule, values: values) {
            return rule.template
        }
        return composer.template ?? ""
    }

    private static func ruleMatches(_ rule: PluginEndpointComposer.TemplateRule, values: [String: String]) -> Bool {
        guard let value = values[rule.field] else { return false }
        if let equals = rule.equals { return value == equals }
        if let prefix = rule.prefix { return value.hasPrefix(prefix) }
        return false
    }

    private static func matchTemplate(
        _ template: String,
        against endpoint: String,
        partsByID: [String: PluginEndpointComposer.Part]
    ) -> [String: String]? {
        guard let segments = parseTemplate(template) else { return nil }
        var regexPattern = "^"
        var capturedOrder: [String] = []
        for segment in segments {
            switch segment {
            case .literal(let literal):
                regexPattern += NSRegularExpression.escapedPattern(for: literal)
            case .placeholder(let id):
                let pattern = partsByID[id]?.pattern ?? (id == "region" ? .region : .bucket)
                let capture = pattern == .region ? "([A-Za-z0-9][A-Za-z0-9-]*)" : "([A-Za-z0-9][A-Za-z0-9.-]*)"
                regexPattern += capture
                capturedOrder.append(id)
            }
        }
        regexPattern += "$"
        guard let regex = try? NSRegularExpression(pattern: regexPattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(endpoint.startIndex..<endpoint.endIndex, in: endpoint)
        guard let match = regex.firstMatch(in: endpoint, options: [], range: range) else { return nil }

        var values: [String: String] = [:]
        for (index, id) in capturedOrder.enumerated() {
            let captureRange = match.range(at: index + 1)
            guard let swiftRange = Range(captureRange, in: endpoint) else { return nil }
            let raw = String(endpoint[swiftRange]).lowercased()
            if let existing = values[id], existing != raw { return nil }
            values[id] = raw
        }
        return values
    }

    private static func existingValuesAgree(
        matched: [String: String],
        existing: [String: String],
        partsByID: [String: PluginEndpointComposer.Part]
    ) -> Bool {
        for (id, value) in matched where partsByID[id] == nil {
            guard let stored = existing[id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !stored.isEmpty else { continue }
            var normalizedStored = stored.lowercased()
            if id == "region", normalizedStored.hasPrefix("oss-") {
                normalizedStored = String(normalizedStored.dropFirst(4))
            }
            if normalizedStored != value.lowercased() { return false }
        }
        return true
    }

    private static func splitResult(
        values: [String: String],
        partsByID: [String: PluginEndpointComposer.Part]
    ) -> DecomposedEndpoint {
        var partValues: [String: String] = [:]
        var fieldValues: [String: String] = [:]
        for (id, value) in values {
            if partsByID[id] != nil {
                partValues[id] = value
            } else {
                fieldValues[id] = value
            }
        }
        return DecomposedEndpoint(partValues: partValues, fieldValues: fieldValues)
    }

    private static func validateBaseURL(
        _ text: String,
        part: PluginEndpointComposer.Part,
        allowInsecureHTTP: Bool
    ) throws -> URL {
        guard !text.isEmpty else {
            throw ValidationError(fieldID: part.id, message: L10n.tr("请填写\(part.label)。"))
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw ValidationError(fieldID: part.id, message: L10n.tr("\(part.label)必须是有效的 HTTPS 地址。"))
        }
        if scheme == "http" {
            guard allowInsecureHTTP else {
                throw ValidationError(fieldID: part.id, message: L10n.tr("\(part.label)必须使用 HTTPS 地址。"))
            }
        } else if scheme != "https" {
            throw ValidationError(fieldID: part.id, message: L10n.tr("\(part.label)必须使用 HTTPS 地址。"))
        }
        if part.forbidPath == true && !url.path.isEmpty && url.path != "/" {
            throw ValidationError(fieldID: part.id, message: L10n.tr("账户 API 地址不应包含存储桶名称，请将名称填写在下方。"))
        }
        return url
    }

    private static func validateValue(
        _ text: String,
        id: String,
        label: String,
        pattern: PluginEndpointComposer.PartPattern?
    ) throws -> String {
        guard !text.isEmpty else {
            throw ValidationError(fieldID: id, message: L10n.tr("请填写\(label)。"))
        }
        switch pattern {
        case .bucket:
            guard text.range(of: #"^[a-z0-9][a-z0-9.\-]*$"#, options: .regularExpression) != nil,
                  !text.contains("..") else {
                throw ValidationError(fieldID: id, message: L10n.tr("存储桶名称只能包含小写字母、数字、短横线或点。"))
            }
            return text
        case .region:
            var normalized = text.lowercased()
            if normalized.hasPrefix("oss-") {
                normalized = String(normalized.dropFirst(4))
            }
            guard normalized.range(of: #"^[a-z0-9][a-z0-9-]*$"#, options: .regularExpression) != nil else {
                throw ValidationError(fieldID: id, message: L10n.tr("存储区域只能包含小写字母、数字和短横线。"))
            }
            return normalized
        case .url, .none:
            guard !text.contains("/"), !text.contains("?"), !text.contains("#"),
                  !text.contains("@"), !text.contains(":"), !text.contains(".."),
                  !text.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }) else {
                throw ValidationError(fieldID: id, message: L10n.tr("\(label)格式无效。"))
            }
            return text
        }
    }
}
