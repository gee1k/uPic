import CryptoKit
import Darwin
import Foundation
import UPicDomain
import UPicEngine
import UPicLocalization
import UPicPlugins

public struct DestinationTestOutcome: Equatable, Sendable {
    public enum CleanupStatus: Equatable, Sendable {
        case cleanedUp
        case notSupported
        case failed(String)
    }

    public let uploadedURL: String
    public let displayURL: String
    public let remoteID: String?
    public let objectKey: String
    public let cleanup: CleanupStatus

    public init(
        uploadedURL: String,
        displayURL: String,
        remoteID: String?,
        objectKey: String,
        cleanup: CleanupStatus
    ) {
        self.uploadedURL = uploadedURL
        self.displayURL = displayURL
        self.remoteID = remoteID
        self.objectKey = objectKey
        self.cleanup = cleanup
    }

    public var statusMessage: String {
        switch cleanup {
        case .cleanedUp:
            L10n.tr("测试上传成功，已自动清理测试文件。") + "\n" + displayURL
        case .notSupported:
            L10n.tr("测试上传成功：\(displayURL)")
        case .failed(let reason):
            L10n.tr("测试上传成功，但未能自动清理测试文件：\(displayURL)") + "\n" + reason
        }
    }
}

/// Runs a one-shot test upload against a destination draft without mutating
/// `LibraryStore` jobs, upload history, or persisted destinations.
struct DestinationTestUploader: Sendable {
    typealias AuthorizationCheck = @Sendable (PluginPackage) async throws -> Void
    typealias HTTPExecutor = @Sendable (URLRequest, URL?) async throws -> PluginResponse

    /// Valid 1×1 RGB PNG (#0A7DFF) used for destination and integration tests.
    static let samplePNGData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
        0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
        0x54, 0x78, 0xDA, 0x63, 0xE0, 0xAA, 0xFD, 0x0F,
        0x00, 0x02, 0x1B, 0x01, 0x87, 0x9A, 0x23, 0x2E,
        0xF2, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
        0x44, 0xAE, 0x42, 0x60, 0x82
    ])

    static let samplePNGSHA256: String = SHA256.hash(data: samplePNGData)
        .map { String(format: "%02x", $0) }
        .joined()

    private let authorize: AuthorizationCheck
    private let runtime: any PluginExecuting
    private let httpExecutor: HTTPExecutor
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone
    private let idGenerator: @Sendable () -> UUID

    init(
        catalog: PluginCatalog,
        runtime: (any PluginExecuting)? = nil,
        httpExecutor: HTTPExecutor? = nil,
        now: @escaping @Sendable () -> Date = { .now },
        timeZone: @escaping @Sendable () -> TimeZone = { .current },
        idGenerator: @escaping @Sendable () -> UUID = { UUID() }
    ) {
        self.authorize = { package in
            guard try await catalog.isEnabled(for: package.manifest.id) else {
                throw PluginFailure.disabled
            }
            try await catalog.requireExecutionAuthorization(for: package)
        }
        self.runtime = runtime ?? QuickJSPluginRuntime(catalog: catalog)
        self.httpExecutor = httpExecutor ?? { request, uploadFile in
            try await NoRedirectTestHTTPClient.send(request, uploadFile: uploadFile)
        }
        self.now = now
        self.timeZone = timeZone
        self.idGenerator = idGenerator
    }

    init(
        authorize: @escaping AuthorizationCheck,
        runtime: any PluginExecuting,
        httpExecutor: @escaping HTTPExecutor,
        now: @escaping @Sendable () -> Date = { .now },
        timeZone: @escaping @Sendable () -> TimeZone = { .current },
        idGenerator: @escaping @Sendable () -> UUID = { UUID() }
    ) {
        self.authorize = authorize
        self.runtime = runtime
        self.httpExecutor = httpExecutor
        self.now = now
        self.timeZone = timeZone
        self.idGenerator = idGenerator
    }

    @concurrent
    func testUpload(destination: Destination, plugin: PluginPackage) async throws -> DestinationTestOutcome {
        try Task.checkCancellation()
        try await authorize(plugin)

        let splitConfig = try Self.splitConfiguration(
            destination.configuration,
            pluginID: destination.pluginID,
            manifest: plugin.manifest,
            displayManifest: plugin.localizedManifest()
        )
        let capability = plugin.manifest.effectiveFileSaveCapability
        try destination.fileSaveOptions.validate(capability: capability)

        let testID = idGenerator()
        let shortID = String(testID.uuidString.lowercased().prefix(8))
        let sourceFilename = "upic-test-\(shortID).png"

        let workspace = try Self.makePrivateWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pngURL = try Self.writeTestPNG(named: sourceFilename, in: workspace)
        try Task.checkCancellation()

        let initialInfo = try UploadFiles.describe(pngURL, name: sourceFilename)
        let currentDate = now()
        let location = try Self.resolveTestLocation(
            options: destination.fileSaveOptions,
            capability: capability,
            sourceFilename: sourceFilename,
            shortID: shortID,
            testID: testID,
            date: currentDate,
            timeZone: timeZone(),
            contentMD5: initialInfo.md5
        )
        let fileInfo = UploadFileInfo(
            name: location.filename,
            size: initialInfo.size,
            mimeType: initialInfo.mimeType,
            sha256: initialInfo.sha256,
            md5: initialInfo.md5
        )

        try Task.checkCancellation()
        let context = PluginContext(
            config: splitConfig.values,
            secrets: splitConfig.secrets,
            file: fileInfo,
            objectKey: location.objectKey,
            now: currentDate
        )
        let prepared = try await PluginUploadStepper.prepare(
            plugin: plugin,
            context: context,
            runtime: runtime,
            authorize: { try await authorize(plugin) },
            send: { req in try await httpExecutor(req, nil) }
        )
        try PluginNetworkPolicy.validate(prepared, plugin: plugin, configuration: splitConfig.values)
        try Task.checkCancellation()

        if let expiry = prepared.expiresAt, expiry <= Int64(now().timeIntervalSince1970) {
            throw UPicError.message(L10n.tr("上传授权已过期，请重试。"))
        }

        guard let uploadURL = URL(string: prepared.url) else {
            throw UPicError.message(L10n.tr("插件返回了无效上传地址。"))
        }
        var request = URLRequest(url: uploadURL)
        request.httpMethod = prepared.method
        for (key, value) in prepared.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let bodyURL = workspace.appendingPathComponent(testID.uuidString + ".body")
        let uploadFile: URL
        switch prepared.body.kind {
        case .multipart:
            let boundary = "uPic-\(UUID().uuidString)"
            try UploadFiles.multipart(file: pngURL, info: fileInfo, body: prepared.body, to: bodyURL, boundary: boundary)
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            uploadFile = bodyURL
        case .jsonBase64:
            try UploadFiles.jsonBase64(file: pngURL, body: prepared.body, to: bodyURL)
            if !prepared.headers.keys.contains(where: { $0.lowercased() == "content-type" }) {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            uploadFile = bodyURL
        case .file:
            uploadFile = pngURL
        }

        try Task.checkCancellation()
        if let preflights = prepared.preflight, !preflights.isEmpty {
            try await authorize(plugin)
            try await runPreflight(preflights)
            try Task.checkCancellation()
        }

        try await authorize(plugin)
        try Task.checkCancellation()
        let response = try await httpExecutor(request, uploadFile)
        try Task.checkCancellation()

        let uploadResult: UploadResult
        do {
            uploadResult = try await runtime.finish(
                plugin: plugin,
                context: context,
                prepared: prepared,
                response: response
            )
        } catch PluginFailure.executionFailed {
            if let message = Self.httpFailureMessage(status: response.status) {
                throw UPicError.message(message)
            }
            throw PluginFailure.executionFailed
        }
        try Task.checkCancellation()

        do {
            try PluginNetworkPolicy.validateResultURL(uploadResult.url)
        } catch {
            throw UPicError.message(L10n.tr("插件返回的结果不是有效的网页链接。"))
        }

        let displayURL = OutputFormat.formatURL(uploadResult.url, urlSuffix: destination.urlSuffix)
        let remoteID = Self.nonEmptyIdentifier(uploadResult.remoteID)
        let cleanup: DestinationTestOutcome.CleanupStatus

        if plugin.manifest.supportsRemoteDelete, let remoteID {
            cleanup = try await attemptRemoteCleanup(
                plugin: plugin,
                configValues: splitConfig.values,
                secrets: splitConfig.secrets,
                remoteKey: Self.nonEmptyIdentifier(location.objectKey) ?? remoteID,
                remoteID: remoteID,
                url: uploadResult.url,
                filename: fileInfo.name
            )
        } else {
            cleanup = .notSupported
        }

        return DestinationTestOutcome(
            uploadedURL: uploadResult.url,
            displayURL: displayURL,
            remoteID: remoteID,
            objectKey: location.objectKey,
            cleanup: cleanup
        )
    }

    private func runPreflight(_ steps: [PreparedPreflightRequest]) async throws {
        let acceptedStatuses: Set<Int> = [200, 201, 204, 301, 405, 409]
        for step in steps {
            try Task.checkCancellation()
            guard let url = URL(string: step.url) else {
                throw UPicError.message(L10n.tr("插件返回了无效上传地址。"))
            }
            var request = URLRequest(url: url)
            request.httpMethod = step.method
            for (key, value) in step.headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            let response = try await httpExecutor(request, nil)
            guard acceptedStatuses.contains(response.status) else {
                if let message = Self.httpFailureMessage(status: response.status) {
                    throw UPicError.message(message)
                }
                throw UPicError.message(L10n.tr("未能完成操作"))
            }
        }
    }

    private func attemptRemoteCleanup(
        plugin: PluginPackage,
        configValues: [String: String],
        secrets: [String: String],
        remoteKey: String,
        remoteID: String,
        url: String,
        filename: String
    ) async throws -> DestinationTestOutcome.CleanupStatus {
        do {
            try Task.checkCancellation()
            try await authorize(plugin)
            let deleteContext = DeleteContext(
                config: configValues,
                secrets: secrets,
                record: DeleteRecordInfo(
                    remoteKey: remoteKey,
                    remoteID: remoteID,
                    url: url,
                    filename: filename
                ),
                now: now()
            )
            let preparedDelete = try await runtime.prepareDelete(plugin: plugin, context: deleteContext)
            try PluginNetworkPolicy.validate(preparedDelete, plugin: plugin, configuration: configValues)
            try await authorize(plugin)
            try Task.checkCancellation()

            guard let deleteURL = URL(string: preparedDelete.url) else {
                return .failed(L10n.tr("插件返回了无效上传地址。"))
            }
            var request = URLRequest(url: deleteURL)
            request.httpMethod = preparedDelete.method
            for (key, value) in preparedDelete.headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if let body = preparedDelete.body {
                request.httpBody = Data(body.utf8)
            }
            let response = try await httpExecutor(request, nil)
            try Task.checkCancellation()

            let result: DeleteResult
            do {
                result = try await runtime.finishDelete(
                    plugin: plugin,
                    context: deleteContext,
                    prepared: preparedDelete,
                    response: response
                )
            } catch PluginFailure.executionFailed {
                if let message = Self.httpFailureMessage(status: response.status) {
                    return .failed(message)
                }
                return .failed(L10n.tr("未能删除远端文件，请检查存储服务状态或权限。"))
            }
            guard result.deleted else {
                return .failed(L10n.tr("未能删除远端文件，请检查存储服务状态或权限。"))
            }
            return .cleanedUp
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
            return .failed(error.localizedDescription)
        }
    }

    static func makePrivateWorkspace(prefix: String = "uPicTestUpload-") throws -> URL {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspace,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return workspace
    }

    static func writeTestPNG(named filename: String, in directory: URL) throws -> URL {
        let dirFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(dirFD) }

        let fileFD = openat(dirFD, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fileFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let writer = FileHandle(fileDescriptor: fileFD, closeOnDealloc: true)
        defer { try? writer.close() }
        try writer.write(contentsOf: samplePNGData)
        try writer.close()
        return directory.appendingPathComponent(filename)
    }

    static func resolveTestLocation(
        options: FileSaveOptions,
        capability: FileSaveCapability,
        sourceFilename: String,
        shortID: String,
        testID: UUID,
        date: Date,
        timeZone: TimeZone,
        contentMD5: String
    ) throws -> FileSaveLocation {
        if capability == .serverAssigned {
            let day = date.formatted(.iso8601.year().month().day().dateSeparator(.dash))
            return FileSaveLocation(objectKey: "\(day)/\(sourceFilename)", filename: sourceFilename)
        }
        var rules = options
        if capability == .filename { rules.directoryMode = .root }
        let resolved = try rules.resolve(
            filename: sourceFilename,
            date: date,
            identifier: testID,
            timeZone: timeZone,
            contentMD5: contentMD5
        )
        // Guard against static custom name templates (e.g. "cover") overwriting or deleting a real file.
        let uuid = testID.uuidString.lowercased()
        if resolved.filename.contains(shortID) || resolved.filename.contains(uuid) {
            return resolved
        }
        let segments = resolved.objectKey.split(separator: "/", omittingEmptySubsequences: false)
        let directory = segments.dropLast().joined(separator: "/")
        let safeKey = directory.isEmpty ? sourceFilename : "\(directory)/\(sourceFilename)"
        guard safeKey.utf8.count <= FileSaveRule.maximumObjectKeyBytes else {
            return FileSaveLocation(objectKey: sourceFilename, filename: sourceFilename)
        }
        return FileSaveLocation(objectKey: safeKey, filename: sourceFilename)
    }

    private static func splitConfiguration(
        _ configuration: [String: String],
        pluginID: String,
        manifest: PluginManifest,
        displayManifest: PluginManifest
    ) throws -> (values: [String: String], secrets: [String: String]) {
        let secretKeys = Set(manifest.fields.filter { $0.type == .secret }.map(\.id))
        var values = configuration.filter { !secretKeys.contains($0.key) }
        let secrets = configuration.filter { secretKeys.contains($0.key) }
        for field in manifest.fields {
            if field.type != .secret, values[field.id] == nil {
                values[field.id] = field.defaultValue
            }
            if field.type == .secret,
               !DestinationFieldPolicy.isActiveSecretField(field, pluginID: pluginID, configuration: configuration) {
                continue
            }
            let value = field.type == .secret ? secrets[field.id] : values[field.id]
            if DestinationFieldPolicy.isFieldRequired(field, pluginID: pluginID, configuration: configuration),
               (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let label = displayManifest.fields.first { $0.id == field.id }?.label ?? field.label
                throw UPicError.message(L10n.tr("请在存储服务配置中填写：\(label)"))
            }
        }
        return (values, secrets)
    }

    private static func nonEmptyIdentifier(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    static func httpFailureMessage(status: Int) -> String? {
        let reason: String
        switch status {
        case 300..<400: reason = L10n.tr("存储服务返回了重定向，请检查服务地址")
        case 400: reason = L10n.tr("存储服务认为上传请求无效，请检查上传目标配置")
        case 401: reason = L10n.tr("存储服务未通过身份验证，请检查访问凭据")
        case 403: reason = L10n.tr("存储服务拒绝访问，请检查访问凭据和上传权限")
        case 404: reason = L10n.tr("存储服务未找到上传地址，请检查服务地址和存储桶")
        case 413: reason = L10n.tr("文件超过存储服务允许的大小")
        case 415: reason = L10n.tr("存储服务不支持此文件类型")
        case 422: reason = L10n.tr("存储服务无法处理此请求，可能是同名文件已存在或参数无效")
        case 429: reason = L10n.tr("上传请求过于频繁，请稍后重试")
        case 500: reason = L10n.tr("存储服务发生内部错误")
        case 502: reason = L10n.tr("存储服务的网关响应异常")
        case 503: reason = L10n.tr("存储服务暂时不可用")
        case 504: reason = L10n.tr("存储服务的网关等待响应超时")
        case 400..<600: reason = L10n.tr("存储服务返回了错误响应")
        default: return nil
        }
        return L10n.tr("\(reason)（HTTP \(status)）。")
    }
}

/// Ephemeral, redirect-denying HTTP client used for test uploads, WebDAV MKCOL
/// preflight, and automatic remote cleanup without storing cookies or credentials.
final class NoRedirectTestHTTPClient: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private static let maximumResponseBytes = 2 * 1024 * 1024
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PluginResponse, any Error>?
    private var session: URLSession?
    private var task: URLSessionTask?
    private var buffer = Data()
    private var terminalError: (any Error)?
    private var cancelled = false

    static func send(
        _ request: URLRequest,
        uploadFile: URL? = nil,
        protocolClasses: [AnyClass]? = nil
    ) async throws -> PluginResponse {
        try Task.checkCancellation()
        let client = NoRedirectTestHTTPClient()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                client.start(request, uploadFile: uploadFile, protocolClasses: protocolClasses, continuation: continuation)
            }
        } onCancel: {
            client.cancel()
        }
    }

    private func start(
        _ request: URLRequest,
        uploadFile: URL?,
        protocolClasses: [AnyClass]?,
        continuation: CheckedContinuation<PluginResponse, any Error>
    ) {
        lock.lock()
        if cancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        var sanitized = request
        sanitized.httpShouldHandleCookies = false
        let task: URLSessionTask
        if let uploadFile {
            task = session.uploadTask(with: sanitized, fromFile: uploadFile)
        } else {
            task = session.dataTask(with: sanitized)
        }
        self.task = task
        lock.unlock()
        task.resume()
    }

    private func cancel() {
        let active = lock.withLock { () -> URLSessionTask? in
            cancelled = true
            return task
        }
        active?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Never forward provider credentials across redirects.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = lock.withLock { () -> Bool in
            guard buffer.count + data.count <= Self.maximumResponseBytes else {
                terminalError = UPicError.message(L10n.tr("存储服务响应超过允许的大小，无法确认上传结果。"))
                return true
            }
            buffer.append(data)
            return false
        }
        if oversized { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, outcome): (CheckedContinuation<PluginResponse, any Error>?, Result<PluginResponse, any Error>) = lock.withLock {
            let continuation = self.continuation
            self.continuation = nil
            self.session = nil
            self.task = nil
            let body = buffer
            buffer = Data()

            if cancelled || ((error as? URLError)?.code == .cancelled && terminalError == nil) {
                return (continuation, .failure(CancellationError()))
            }
            if let failure = terminalError ?? error {
                return (continuation, .failure(failure))
            }
            guard let http = task.response as? HTTPURLResponse else {
                return (continuation, .failure(UPicError.message(L10n.tr("未收到存储服务响应，请检查远端文件。"))))
            }
            let headers = http.allHeaderFields.reduce(into: [String: String]()) { partial, item in
                partial[String(describing: item.key).lowercased()] = String(describing: item.value)
            }
            return (continuation, .success(PluginResponse(
                status: http.statusCode,
                headers: headers,
                body: String(data: body, encoding: .utf8) ?? ""
            )))
        }
        session.invalidateAndCancel()
        continuation?.resume(with: outcome)
    }
}
