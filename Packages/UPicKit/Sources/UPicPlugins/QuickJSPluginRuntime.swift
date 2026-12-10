import Foundation
import CryptoKit
import CQuickJS
import UPicDomain

public struct PluginRuntimeLimits: Sendable {
    public var memoryBytes: Int
    public var stackBytes: Int
    public var timeoutMilliseconds: UInt32
    public var maximumJSONBytes: Int
    public init(memoryBytes: Int = 32 * 1024 * 1024, stackBytes: Int = 512 * 1024,
                timeoutMilliseconds: UInt32 = 1000, maximumJSONBytes: Int = 1024 * 1024) {
        self.memoryBytes = memoryBytes; self.stackBytes = stackBytes
        self.timeoutMilliseconds = timeoutMilliseconds; self.maximumJSONBytes = maximumJSONBytes
    }
    public static let `default` = Self()
}

/// Fresh interpreter per hook. No libc, module loader, networking, filesystem,
/// timers or event loop are installed. This is not an OS process sandbox.
public struct QuickJSPluginRuntime: PluginExecuting {
    private let catalog: PluginCatalog
    private let limits: PluginRuntimeLimits
    public init(catalog: PluginCatalog, limits: PluginRuntimeLimits = .default) {
        self.catalog = catalog; self.limits = limits
    }
    private struct PreparedStepEnvelope: Decodable {
        let nextRequest: PreparedStepRequest
        let state: String?
    }

    public func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload {
        switch try await prepareStep(plugin: plugin, context: context) {
        case .upload(let prepared):
            return prepared
        case .request:
            throw PluginFailure.invalidRequest
        }
    }

    public func prepareStep(plugin: PluginPackage, context: PluginContext) async throws -> PluginPrepareOutcome {
        let data = try await invoke(plugin: plugin, hook: "prepareUpload", input: JSONEncoder().encode(context))
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["nextRequest"] != nil {
            guard plugin.manifest.supportsUploadSteps else {
                throw PluginFailure.unsupportedCapabilities(["upload.steps"])
            }
            guard object["url"] == nil, object["body"] == nil else {
                throw PluginFailure.invalidRequest
            }
            let envelope: PreparedStepEnvelope
            do { envelope = try JSONDecoder().decode(PreparedStepEnvelope.self, from: data) }
            catch { throw PluginFailure.executionFailed }
            if let state = envelope.state, state.utf8.count > 65_536 {
                throw PluginFailure.resourceLimit
            }
            try PluginNetworkPolicy.validate(envelope.nextRequest, plugin: plugin, configuration: context.config)
            return .request(envelope.nextRequest, state: envelope.state)
        }
        let prepared: PreparedUpload
        do { prepared = try JSONDecoder().decode(PreparedUpload.self, from: data) }
        catch { throw PluginFailure.executionFailed }
        try PluginNetworkPolicy.validate(prepared, plugin: plugin, configuration: context.config)
        return .upload(prepared)
    }
    private struct FinishUploadPayload: Encodable {
        let config: [String: String]
        let secrets: [String: String]
        let file: UploadFileInfo
        let objectKey: String
        let timestamp: String
        let nowSeconds: Int64
        let prepared: PreparedUpload
        let response: PluginResponse

        init(context: PluginContext, prepared: PreparedUpload, response: PluginResponse) {
            self.config = context.config
            self.secrets = context.secrets
            self.file = context.file
            self.objectKey = context.objectKey
            self.timestamp = context.timestamp
            self.nowSeconds = context.nowSeconds
            self.prepared = prepared
            self.response = response
        }
    }

    private struct FinishDeleteResponsePayload: Encodable {
        let status: Int
        let headers: [String: String]
        let bodyText: String
        let body: String

        init(_ response: PluginResponse) {
            self.status = response.status
            self.headers = response.headers
            self.bodyText = response.body
            self.body = response.body
        }
    }

    private struct FinishDeletePayload: Encodable {
        let config: [String: String]
        let secrets: [String: String]
        let record: DeleteRecordInfo
        let timestamp: String
        let nowSeconds: Int64
        let prepared: PreparedDelete
        let response: FinishDeleteResponsePayload

        init(context: DeleteContext, prepared: PreparedDelete, response: PluginResponse) {
            self.config = context.config
            self.secrets = context.secrets
            self.record = context.record
            self.timestamp = context.timestamp
            self.nowSeconds = context.nowSeconds
            self.prepared = prepared
            self.response = FinishDeleteResponsePayload(response)
        }
    }

    public func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload,
                       response: PluginResponse) async throws -> UploadResult {
        // Preserve SDK v1's flat context in a single JSONEncoder pass.
        let input = try JSONEncoder().encode(FinishUploadPayload(context: context, prepared: prepared, response: response))
        let data = try await invoke(plugin: plugin, hook: "finishUpload", input: input)
        let result: UploadResult
        do { result = try JSONDecoder().decode(UploadResult.self, from: data) }
        catch { throw PluginFailure.executionFailed }
        try PluginNetworkPolicy.validateResultURL(result.url)
        guard (result.remoteID?.utf8.count ?? 0) <= 4096 else { throw PluginFailure.resourceLimit }
        return result
    }
    public func prepareDelete(plugin: PluginPackage, context: DeleteContext) async throws -> PreparedDelete {
        guard plugin.manifest.supportsRemoteDelete else {
            throw PluginFailure.unsupportedCapabilities(["object.delete"])
        }
        let data = try await invoke(plugin: plugin, hook: "prepareDelete", input: JSONEncoder().encode(context))
        let prepared: PreparedDelete
        do { prepared = try JSONDecoder().decode(PreparedDelete.self, from: data) }
        catch { throw PluginFailure.executionFailed }
        try PluginNetworkPolicy.validate(prepared, plugin: plugin, configuration: context.config)
        return prepared
    }
    public func finishDelete(plugin: PluginPackage, context: DeleteContext, prepared: PreparedDelete,
                             response: PluginResponse) async throws -> DeleteResult {
        guard plugin.manifest.supportsRemoteDelete else {
            throw PluginFailure.unsupportedCapabilities(["object.delete"])
        }
        let input = try JSONEncoder().encode(FinishDeletePayload(context: context, prepared: prepared, response: response))
        let data = try await invoke(plugin: plugin, hook: "finishDelete", input: input)
        let result: DeleteResult
        do { result = try JSONDecoder().decode(DeleteResult.self, from: data) }
        catch { throw PluginFailure.executionFailed }
        return result
    }
    private func invoke(plugin: PluginPackage, hook: String, input: Data) async throws -> Data {
        try Task.checkCancellation()
        let source = try await catalog.authorizedSource(for: plugin)
        guard input.count <= limits.maximumJSONBytes, limits.maximumJSONBytes > 0,
              limits.memoryBytes >= 1024 * 1024, limits.memoryBytes <= 128 * 1024 * 1024,
              limits.stackBytes >= 64 * 1024, limits.stackBytes <= 1024 * 1024,
              limits.timeoutMilliseconds > 0, limits.timeoutMilliseconds <= 10_000 else { throw PluginFailure.resourceLimit }
        let cancellation = ExecutionCancellation()
        let limits = self.limits
        return try await withTaskCancellationHandler {
            let result = try await InterpreterExecutor.shared.run(source: source, hook: hook, input: input,
                                                                  limits: limits, cancellation: cancellation)
            try Task.checkCancellation()
            return result
        } onCancel: { cancellation.cancel() }
    }
    fileprivate static func execute(source: String, hook: String, input: Data,
                                limits: PluginRuntimeLimits, cancellation: ExecutionCancellation) throws -> Data {
        // QuickJS's JS_ParseJSON requires input[input_length] == '\0' as its EOF sentinel.
        // Appending a single NUL byte avoids allocating/validating an intermediate String.
        var nullTerminatedInput = input
        nullTerminatedInput.append(0)
        let inputLength = input.count
        var output: UnsafeMutablePointer<CChar>?
        let opaque = Unmanaged.passUnretained(cancellation).toOpaque()
        let code = source.withCString { sourcePointer in
            hook.withCString { hookPointer in
                nullTerminatedInput.withUnsafeBytes { rawBuffer in
                    let inputPointer = rawBuffer.bindMemory(to: CChar.self).baseAddress!
                    return upic_js_run(sourcePointer, source.utf8.count, hookPointer, inputPointer, inputLength,
                                       limits.memoryBytes, limits.stackBytes, limits.timeoutMilliseconds,
                                       limits.maximumJSONBytes, cryptoCallback, cancellationCallback, opaque, &output)
                }
            }
        }
        defer { if let output { upic_free(output) } }
        switch code {
        case 0:
            guard let output else { throw PluginFailure.executionFailed }
            return Data(bytes: output, count: strlen(output))
        case 2: throw PluginFailure.interrupted
        case 3: throw PluginFailure.resourceLimit
        default: throw PluginFailure.executionFailed
        }
    }
}

/// Serialize interpreters to cap concurrent heap usage and keep synchronous C
/// hooks off the main actor. Cancellation is checked again after queueing.
private actor InterpreterExecutor {
    static let shared = InterpreterExecutor()
    func run(source: String, hook: String, input: Data, limits: PluginRuntimeLimits,
             cancellation: ExecutionCancellation) throws -> Data {
        guard !cancellation.isCancelled else { throw CancellationError() }
        return try QuickJSPluginRuntime.execute(source: source, hook: hook, input: input, limits: limits, cancellation: cancellation)
    }
}

fileprivate final class ExecutionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func cancel() { lock.withLock { value = true } }
    var isCancelled: Bool { lock.withLock { value } }
}
private let cancellationCallback: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { opaque in
    guard let opaque else { return 1 }
    return Unmanaged<ExecutionCancellation>.fromOpaque(opaque).takeUnretainedValue().isCancelled ? 1 : 0
}
private let cryptoCallback: @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? = { pointer in
    guard let pointer else { return nil }
    let data = Data(bytes: pointer, count: strlen(pointer))
    guard let request = try? JSONSerialization.jsonObject(with: data) as? [Any],
          let operation = request.first as? Int else { return nil }
    if operation >= 3 {
        guard request.count == 2, let options = request[1] as? [String: Any],
              let encoded = try? JSONSerialization.data(withJSONObject: options),
              let result = try? PluginKeyMaterial.evaluate(operation: operation, options: encoded) else { return nil }
        return strdup(result)
    }
    let arguments = request.dropFirst().compactMap { $0 as? String }
    guard arguments.count == request.count - 1,
          let result = try? PluginCrypto.evaluate(operation: operation, arguments: arguments) else { return nil }
    return strdup(result)
}

enum PluginCrypto {
    static func evaluate(operation: Int, arguments: [String]) throws -> String {
        if operation == 2, arguments.count == 1 { return Data(arguments[0].utf8).base64EncodedString() }
        let algorithm = arguments.first?.lowercased().replacingOccurrences(of: "-", with: "") ?? ""
        let digest: Data
        let encoding: String
        if operation == 0, (2...3).contains(arguments.count) {
            let data = Data(arguments[1].utf8)
            encoding = arguments.count == 3 ? arguments[2] : "hex"
            switch algorithm {
            case "sha512": digest = Data(SHA512.hash(data: data))
            case "sha384": digest = Data(SHA384.hash(data: data))
            case "sha256": digest = Data(SHA256.hash(data: data))
            case "sha1": digest = Data(Insecure.SHA1.hash(data: data))
            case "md5": digest = Data(Insecure.MD5.hash(data: data))
            default: throw PluginFailure.executionFailed
            }
        } else if operation == 1, (3...5).contains(arguments.count) {
            let keyEncoding = arguments.count == 5 ? arguments[4] : "utf8"
            let key = SymmetricKey(data: try decode(arguments[1], encoding: keyEncoding))
            let message = Data(arguments[2].utf8)
            encoding = arguments.count >= 4 ? arguments[3] : "hex"
            switch algorithm {
            case "sha512": digest = Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
            case "sha384": digest = Data(HMAC<SHA384>.authenticationCode(for: message, using: key))
            case "sha256": digest = Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
            case "sha1": digest = Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
            case "md5": digest = Data(HMAC<Insecure.MD5>.authenticationCode(for: message, using: key))
            default: throw PluginFailure.executionFailed
            }
        } else { throw PluginFailure.executionFailed }
        switch encoding {
        case "hex": return digest.map { String(format: "%02x", $0) }.joined()
        case "base64": return digest.base64EncodedString()
        default: throw PluginFailure.executionFailed
        }
    }
    private static func decode(_ string: String, encoding: String) throws -> Data {
        switch encoding {
        case "utf8": return Data(string.utf8)
        case "base64":
            guard let data = Data(base64Encoded: string) else { throw PluginFailure.executionFailed }
            return data
        case "hex":
            let bytes = Array(string.utf8)
            // Swift integer parsing accepts signs ("+1", "-0"). Encoded key
            // octets must contain only ASCII hex digits, never signed numbers.
            guard bytes.count.isMultiple(of: 2), bytes.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { throw PluginFailure.executionFailed }
            var result = Data()
            for offset in stride(from: 0, to: bytes.count, by: 2) {
                guard let value = UInt8(String(decoding: bytes[offset..<(offset + 2)], as: UTF8.self), radix: 16) else { throw PluginFailure.executionFailed }
                result.append(value)
            }
            return result
        default: throw PluginFailure.executionFailed
        }
    }
}
