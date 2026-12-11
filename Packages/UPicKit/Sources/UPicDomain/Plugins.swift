import UPicLocalization
import Foundation

public struct PluginField: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, secret, choice, toggle }
    /// Input and presentation semantics: iOS shows identifiers as readable text;
    /// keys and tokens stay masked. Both still belong exclusively to ctx.secrets.
    public enum CredentialRole: String, Codable, Sendable { case identifier, secret }
    public struct Option: Codable, Equatable, Hashable, Sendable {
        public var value: String
        public var label: String
        public init(value: String, label: String) { self.value = value; self.label = label }
    }
    public var id: String
    public var label: String
    public var type: Kind
    public var required: Bool
    public var placeholder: String?
    public var defaultValue: String?
    public var help: String?
    public var options: [Option]?
    public var credentialRole: CredentialRole?
    /// Native multiline editing for text/secret fields. True requires protocol 2
    /// and config.multiline; nil/false preserves the existing single-line editor.
    /// Values retain their original whitespace and line endings when saved.
    public var multiline: Bool?
    public init(id: String, label: String, type: Kind = .text, required: Bool = false,
                placeholder: String? = nil, defaultValue: String? = nil,
                help: String? = nil, options: [Option]? = nil, credentialRole: CredentialRole? = nil,
                multiline: Bool? = nil) {
        self.id = id; self.label = label; self.type = type; self.required = required
        self.placeholder = placeholder; self.defaultValue = defaultValue; self.help = help; self.options = options
        self.credentialRole = credentialRole
        self.multiline = multiline
    }
}

/// Naming supported by a storage protocol, not a grant of file access.
public enum FileSaveCapability: String, Codable, Sendable {
    case serverAssigned, filename, objectKey
}

/// Declarative endpoint builder for composing an `endpointField` from friendly parts
/// (e.g. bucket + region template or base URL + bucket path) while keeping exact-origin
/// network validation and existing stored `endpoint` format intact.
public struct PluginEndpointComposer: Codable, Equatable, Hashable, Sendable {
    public enum Mode: String, Codable, Hashable, Sendable {
        case appendPath
        case template
    }
    public enum PartPattern: String, Codable, Hashable, Sendable {
        case bucket
        case region
        case url
    }
    public struct Part: Codable, Identifiable, Equatable, Hashable, Sendable {
        public var id: String
        public var label: String
        public var placeholder: String?
        public var defaultValue: String?
        public var help: String?
        public var options: [PluginField.Option]?
        public var pattern: PartPattern?
        public var forbidPath: Bool?
        public init(id: String, label: String, placeholder: String? = nil, defaultValue: String? = nil,
                    help: String? = nil, options: [PluginField.Option]? = nil,
                    pattern: PartPattern? = nil, forbidPath: Bool? = nil) {
            self.id = id; self.label = label; self.placeholder = placeholder
            self.defaultValue = defaultValue; self.help = help; self.options = options
            self.pattern = pattern; self.forbidPath = forbidPath
        }
    }
    public struct TemplateRule: Codable, Equatable, Hashable, Sendable {
        public var field: String
        public var equals: String?
        public var prefix: String?
        public var template: String
        public init(field: String, equals: String? = nil, prefix: String? = nil, template: String) {
            self.field = field; self.equals = equals; self.prefix = prefix; self.template = template
        }
    }
    public var targetField: String
    public var mode: Mode
    public var template: String?
    public var templateRules: [TemplateRule]?
    public var parts: [Part]?
    public init(targetField: String, mode: Mode, template: String? = nil,
                templateRules: [TemplateRule]? = nil, parts: [Part]? = nil) {
        self.targetField = targetField; self.mode = mode; self.template = template
        self.templateRules = templateRules; self.parts = parts
    }
}

/// Declarative service variant owned by a protocol plugin (e.g. R2, Amazon S3, MinIO
/// inside `app.upic.s3`), keeping provider copy, defaults, region presets, and endpoint
/// composition inside the plugin package rather than hardcoded in the host app.
public struct PluginPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public struct FieldOverride: Codable, Equatable, Hashable, Sendable {
        public var label: String?
        public var placeholder: String?
        public var help: String?
        public var defaultValue: String?
        public var options: [PluginField.Option]?
        public var hiddenWhenDefault: Bool?
        public init(label: String? = nil, placeholder: String? = nil, help: String? = nil,
                    defaultValue: String? = nil, options: [PluginField.Option]? = nil,
                    hiddenWhenDefault: Bool? = nil) {
            self.label = label; self.placeholder = placeholder; self.help = help
            self.defaultValue = defaultValue; self.options = options
            self.hiddenWhenDefault = hiddenWhenDefault
        }
    }
    public var id: String
    public var name: String
    public var subtitle: String?
    public var brand: String?
    public var matchHostSuffixes: [String]?
    public var matchHostContains: [String]?
    public var fieldOverrides: [String: FieldOverride]?
    public var endpointComposer: PluginEndpointComposer?
    public init(id: String, name: String, subtitle: String? = nil, brand: String? = nil,
                matchHostSuffixes: [String]? = nil, matchHostContains: [String]? = nil,
                fieldOverrides: [String: FieldOverride]? = nil,
                endpointComposer: PluginEndpointComposer? = nil) {
        self.id = id; self.name = name; self.subtitle = subtitle; self.brand = brand
        self.matchHostSuffixes = matchHostSuffixes; self.matchHostContains = matchHostContains
        self.fieldOverrides = fieldOverrides; self.endpointComposer = endpointComposer
    }
}

public struct PluginManifest: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    /// Manifest protocol version. Version 2 adds enforced runtime requirements;
    /// its hooks and JSON payloads retain version 1's invocation contract.
    public var sdkVersion: Int
    /// Required native features, not permissions. Nonempty declarations require
    /// protocol 2 so older hosts reject the package rather than ignore this key.
    public var requiredCapabilities: [String]?
    /// Omitted declarations preserve server-assigned naming. Client-controlled
    /// names/keys require protocol 2 and the upload.naming host capability.
    public var fileSaveCapability: FileSaveCapability?
    public var effectiveFileSaveCapability: FileSaveCapability { fileSaveCapability ?? .serverAssigned }
    public var supportsRemoteDelete: Bool { requiredCapabilities?.contains("object.delete") == true }
    public var supportsUploadSteps: Bool { requiredCapabilities?.contains("upload.steps") == true }
    public var publisher: String
    public var description: String
    /// BCP-47 language of the inline display copy. Required when catalogs are declared.
    /// IDs, defaults, permissions and stored configuration are never localized.
    public var defaultLocale: String?
    /// Optional language-to-package-path map, e.g. ["en": "locales/en.json"].
    /// Static UTF-8 JSON catalogs contain display overrides using stable keys.
    public var localizations: [String: String]?
    public var entry: String
    public var homepage: String?
    public var updateURL: String?
    public var allowedHosts: [String]
    public var endpointFields: [String]
    public var fields: [PluginField]
    /// Optional plugin-declared service variants; requires protocol 2 and `config.presets`.
    public var presets: [PluginPreset]?
    /// Optional plugin-level endpoint composer; requires protocol 2 and `config.presets`.
    public var endpointComposer: PluginEndpointComposer?
    public init(id: String, name: String, version: String = "1.0.0", sdkVersion: Int = 1,
                publisher: String = "uPic", description: String = "", entry: String = "plugin.js",
                homepage: String? = nil, updateURL: String? = nil, allowedHosts: [String] = [],
                endpointFields: [String] = [], fields: [PluginField] = [], requiredCapabilities: [String]? = nil,
                fileSaveCapability: FileSaveCapability? = nil,
                defaultLocale: String? = nil, localizations: [String: String]? = nil,
                presets: [PluginPreset]? = nil, endpointComposer: PluginEndpointComposer? = nil) {
        self.id = id; self.name = name; self.version = version; self.sdkVersion = sdkVersion
        self.publisher = publisher; self.description = description; self.entry = entry
        self.homepage = homepage; self.updateURL = updateURL; self.allowedHosts = allowedHosts
        self.endpointFields = endpointFields; self.fields = fields
        self.requiredCapabilities = requiredCapabilities
        self.fileSaveCapability = fileSaveCapability
        self.defaultLocale = defaultLocale; self.localizations = localizations
        self.presets = presets; self.endpointComposer = endpointComposer
    }
}

public struct PluginPackage: Equatable, Sendable {
    public var manifest: PluginManifest
    public var directory: URL
    public var isBundled: Bool
    /// Validated catalogs captured with the immutable package snapshot; rendering does no I/O.
    public let localizationCatalogs: [String: [String: String]]
    public init(manifest: PluginManifest, directory: URL, isBundled: Bool = false,
                localizationCatalogs: [String: [String: String]] = [:]) {
        self.manifest = manifest; self.directory = directory; self.isBundled = isBundled
        self.localizationCatalogs = localizationCatalogs
    }
}

public struct UploadFileInfo: Codable, Equatable, Sendable {
    /// Rendered upload basename, using the processed file's actual extension.
    /// The host retains the original display name separately in the job/history.
    public var name: String
    public var size: Int64
    public var mimeType: String
    public var sha256: String
    public var md5: String
    public init(name: String, size: Int64, mimeType: String, sha256: String, md5: String) {
        self.name = name; self.size = size; self.mimeType = mimeType; self.sha256 = sha256; self.md5 = md5
    }
}

public struct PluginStepContext: Codable, Equatable, Sendable {
    public var index: Int
    public var state: String?
    public var response: PluginResponse
    public init(index: Int, state: String? = nil, response: PluginResponse) {
        self.index = index; self.state = state; self.response = response
    }
}

public struct PluginContext: Codable, Sendable {
    public var config: [String: String]
    public var secrets: [String: String]
    public var file: UploadFileInfo
    /// Decoded, rendered task key. Plugins encode it for their own wire protocol.
    public var objectKey: String
    public var timestamp: String
    public var nowSeconds: Int64
    /// Present only on subsequent `prepareUpload` turns after a `upload.steps` host HTTP step.
    public var step: PluginStepContext?
    public init(config: [String: String], secrets: [String: String], file: UploadFileInfo,
                objectKey: String, now: Date = .now, step: PluginStepContext? = nil) {
        self.config = config; self.secrets = secrets; self.file = file; self.objectKey = objectKey
        self.timestamp = ISO8601DateFormatter().string(from: now)
        self.nowSeconds = Int64(now.timeIntervalSince1970)
        self.step = step
    }
}

public struct UploadBody: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case file
        case multipart
        case jsonBase64 = "json-base64"
    }
    public var kind: Kind
    public var fields: [String: String]?
    public var fileField: String?
    public init(kind: Kind, fields: [String: String]? = nil, fileField: String? = nil) {
        self.kind = kind; self.fields = fields; self.fileField = fileField
    }
}

public struct PreparedStepRequest: Codable, Equatable, Sendable {
    public var method: String
    public var url: String
    public var headers: [String: String]
    public var body: String?
    public init(method: String, url: String, headers: [String: String] = [:], body: String? = nil) {
        self.method = method; self.url = url; self.headers = headers; self.body = body
    }
    private enum CodingKeys: String, CodingKey { case method, url, headers, body }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        method = try values.decode(String.self, forKey: .method)
        url = try values.decode(String.self, forKey: .url)
        headers = try values.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        body = try values.decodeIfPresent(String.self, forKey: .body)
    }
}

public enum PluginPrepareOutcome: Equatable, Sendable {
    case upload(PreparedUpload)
    case request(PreparedStepRequest, state: String?)
}

public struct PreparedPreflightRequest: Codable, Equatable, Sendable {
    public var method: String
    public var url: String
    public var headers: [String: String]
    public init(method: String, url: String, headers: [String: String] = [:]) {
        self.method = method; self.url = url; self.headers = headers
    }
    private enum CodingKeys: String, CodingKey { case method, url, headers }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        method = try values.decode(String.self, forKey: .method)
        url = try values.decode(String.self, forKey: .url)
        headers = try values.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
    }
}

public struct PreparedUpload: Codable, Equatable, Sendable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: UploadBody
    public var idempotent: Bool
    public var expiresAt: Int64?
    public var resultURL: String?
    public var preflight: [PreparedPreflightRequest]?
    public init(url: String, method: String, headers: [String: String] = [:], body: UploadBody,
                idempotent: Bool = false, expiresAt: Int64? = nil, resultURL: String? = nil,
                preflight: [PreparedPreflightRequest]? = nil) {
        self.url = url; self.method = method; self.headers = headers; self.body = body
        self.idempotent = idempotent; self.expiresAt = expiresAt; self.resultURL = resultURL
        self.preflight = preflight
    }
}

public struct PluginResponse: Codable, Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: String
    public init(status: Int, headers: [String: String] = [:], body: String) {
        self.status = status; self.headers = headers; self.body = body
    }
}

public struct UploadResult: Codable, Equatable, Sendable {
    public var url: String
    public var remoteID: String?
    public init(url: String, remoteID: String? = nil) { self.url = url; self.remoteID = remoteID }
}

public struct DeleteRecordInfo: Codable, Equatable, Sendable {
    public var remoteKey: String?
    public var remoteID: String?
    public var url: String
    public var filename: String
    public init(remoteKey: String? = nil, remoteID: String? = nil, url: String, filename: String) {
        self.remoteKey = remoteKey; self.remoteID = remoteID; self.url = url; self.filename = filename
    }
}

public struct DeleteContext: Codable, Sendable {
    public var config: [String: String]
    public var secrets: [String: String]
    public var record: DeleteRecordInfo
    public var timestamp: String
    public var nowSeconds: Int64
    public init(config: [String: String], secrets: [String: String], record: DeleteRecordInfo, now: Date = .now) {
        self.config = config; self.secrets = secrets; self.record = record
        self.timestamp = ISO8601DateFormatter().string(from: now)
        self.nowSeconds = Int64(now.timeIntervalSince1970)
    }
}

public struct PreparedDelete: Codable, Equatable, Sendable {
    public var method: String
    public var url: String
    public var headers: [String: String]
    public var body: String?
    public init(method: String, url: String, headers: [String: String] = [:], body: String? = nil) {
        self.method = method; self.url = url; self.headers = headers; self.body = body
    }
    private enum CodingKeys: String, CodingKey { case method, url, headers, body }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        method = try values.decode(String.self, forKey: .method)
        url = try values.decode(String.self, forKey: .url)
        headers = try values.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        body = try values.decodeIfPresent(String.self, forKey: .body)
    }
}

public struct DeleteResult: Codable, Equatable, Sendable {
    public var deleted: Bool
    public init(deleted: Bool) { self.deleted = deleted }
}

public protocol PluginExecuting: Sendable {
    func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload
    func prepareStep(plugin: PluginPackage, context: PluginContext) async throws -> PluginPrepareOutcome
    func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload,
                response: PluginResponse) async throws -> UploadResult
    func prepareDelete(plugin: PluginPackage, context: DeleteContext) async throws -> PreparedDelete
    func finishDelete(plugin: PluginPackage, context: DeleteContext, prepared: PreparedDelete,
                      response: PluginResponse) async throws -> DeleteResult
}

public extension PluginExecuting {
    func prepareStep(plugin: PluginPackage, context: PluginContext) async throws -> PluginPrepareOutcome {
        try await .upload(prepare(plugin: plugin, context: context))
    }
    func prepareDelete(plugin: PluginPackage, context: DeleteContext) async throws -> PreparedDelete {
        throw UPicError.message(L10n.tr("此存储服务插件不支持删除远端文件。"))
    }
    func finishDelete(plugin: PluginPackage, context: DeleteContext, prepared: PreparedDelete,
                      response: PluginResponse) async throws -> DeleteResult {
        throw UPicError.message(L10n.tr("此存储服务插件不支持删除远端文件。"))
    }
}

public enum UPicError: LocalizedError, Sendable {
    case message(String)
    public var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
}
