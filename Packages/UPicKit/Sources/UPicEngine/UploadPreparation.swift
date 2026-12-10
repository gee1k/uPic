import Foundation
import UPicDomain
import UPicLocalization
import UPicPlugins

/// Runs bounded host-mediated `upload.steps` preparation loops so plugins stay pure
/// synchronous QuickJS functions while supporting OAuth token refresh or album lookup.
public enum PluginUploadStepper {
    public static let maxSteps = 4
    public static let maxStepResponseBytes = 512 * 1024

    public static func prepare(
        plugin: PluginPackage,
        context: PluginContext,
        runtime: any PluginExecuting,
        authorize: @Sendable () async throws -> Void,
        send: @Sendable (URLRequest) async throws -> PluginResponse
    ) async throws -> PreparedUpload {
        var current = context
        current.step = nil
        for stepIndex in 0...maxSteps {
            try Task.checkCancellation()
            switch try await runtime.prepareStep(plugin: plugin, context: current) {
            case .upload(let prepared):
                try PluginNetworkPolicy.validate(prepared, plugin: plugin, configuration: context.config)
                return prepared
            case .request(let stepRequest, let state):
                guard plugin.manifest.supportsUploadSteps else {
                    throw PluginFailure.unsupportedCapabilities(["upload.steps"])
                }
                guard stepIndex < maxSteps else {
                    throw PluginFailure.resourceLimit
                }
                try PluginNetworkPolicy.validate(stepRequest, plugin: plugin, configuration: context.config)
                try await authorize()
                try Task.checkCancellation()
                guard let url = URL(string: stepRequest.url) else {
                    throw UPicError.message(L10n.tr("插件返回了无效上传地址。"))
                }
                var request = URLRequest(url: url)
                request.httpMethod = stepRequest.method
                for (key, value) in stepRequest.headers {
                    request.setValue(value, forHTTPHeaderField: key)
                }
                if let body = stepRequest.body {
                    request.httpBody = Data(body.utf8)
                }
                let response = try await send(request)
                try Task.checkCancellation()
                guard response.body.utf8.count <= maxStepResponseBytes else {
                    throw UPicError.message(L10n.tr("存储服务响应超过允许的大小，无法确认上传结果。"))
                }
                current.step = PluginStepContext(index: stepIndex + 1, state: state, response: response)
            }
        }
        throw PluginFailure.resourceLimit
    }
}

/// Disk and ImageIO work must not occupy the coordinator's executor. These
/// calls stay in the caller's Task, including its cancellation state.
enum UploadPreparation {
    @concurrent static func stage(_ source: URL, directory: URL, id: UUID, options: ImageOptions) async throws -> URL {
        try await stageWithMetadata(source, directory: directory, id: id, options: options).url
    }

    @concurrent static func stageWithMetadata(_ source: URL, directory: URL, id: UUID, options: ImageOptions) async throws -> UploadFiles.StagedUploadFile {
        try Task.checkCancellation()
        let staged = try UploadFiles.stageWithMetadata(source, directory: directory, id: id, options: options)
        do {
            try Task.checkCancellation()
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staged.url)
            throw error
        }
    }

    @concurrent static func describe(_ file: URL, name: String) async throws -> UploadFileInfo {
        try Task.checkCancellation()
        let info = try UploadFiles.describe(file, name: name)
        try Task.checkCancellation()
        return info
    }

    @concurrent static func multipart(file: URL, info: UploadFileInfo, body: UploadBody,
                                      to output: URL, boundary: String) async throws {
        try Task.checkCancellation()
        try UploadFiles.multipart(file: file, info: info, body: body, to: output, boundary: boundary)
        try Task.checkCancellation()
    }

    @concurrent static func jsonBase64(file: URL, body: UploadBody, to output: URL) async throws {
        try Task.checkCancellation()
        try UploadFiles.jsonBase64(file: file, body: body, to: output)
        try Task.checkCancellation()
    }

    @concurrent static func thumbnail(_ file: URL) async throws -> Data? {
        try Task.checkCancellation()
        let bytes = UploadFiles.thumbnail(file)
        try Task.checkCancellation()
        return bytes
    }
}
