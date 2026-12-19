import Foundation
import Network
import UPicLocalization

/// Pure-Swift `Network.framework` HTTP/1.1 loopback server strictly bound to
/// `127.0.0.1`. Serves standard MCP Streamable HTTP (`/mcp`) alongside local
/// CLI endpoints (`/v1/health`, `/v1/tools/<name>`, `/v1/upload`).
public actor LoopbackHTTPServer {
    public struct HTTPRequest: Sendable {
        public let method: String
        public let path: String
        public let headers: [String: String]
        public let body: Data
    }

    public struct HTTPResponse: Sendable {
        public let statusCode: Int
        public let reasonPhrase: String
        public let headers: [String: String]
        public let body: Data

        public init(
            statusCode: Int,
            reasonPhrase: String,
            headers: [String: String] = [:],
            body: Data = Data()
        ) {
            self.statusCode = statusCode
            self.reasonPhrase = reasonPhrase
            self.headers = headers
            self.body = body
        }

        public static func json(_ statusCode: Int, _ reason: String, value: JSONValue, extraHeaders: [String: String] = [:]) -> HTTPResponse {
            let data = (try? value.encodedData()) ?? Data("{}".utf8)
            var headers = extraHeaders
            headers["Content-Type"] = "application/json; charset=utf-8"
            return HTTPResponse(statusCode: statusCode, reasonPhrase: reason, headers: headers, body: data)
        }

        public func serialized() -> Data {
            var lines: [String] = [
                "HTTP/1.1 \(statusCode) \(reasonPhrase)",
                "Content-Length: \(body.count)",
                "Connection: close",
                "Cache-Control: no-store",
                "X-Content-Type-Options: nosniff"
            ]
            for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
                lines.append("\(key): \(value)")
            }
            var raw = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
            raw.append(body)
            return raw
        }
    }

    private let engine: AutomationEngine
    private let mcpHandler: MCPHandler
    private let serverVersion: String
    private let queue = DispatchQueue(label: "com.svend.uPic.automation.http", qos: .userInitiated)

    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    public private(set) var boundPort: UInt16?
    public var isRunning: Bool { listener != nil && boundPort != nil }

    public init(engine: AutomationEngine, serverVersion: String = "2.1.0") {
        self.engine = engine
        self.serverVersion = serverVersion
        self.mcpHandler = MCPHandler(engine: engine, serverVersion: serverVersion)
    }

    /// Starts listening strictly on `127.0.0.1`. Pass `0` for an ephemeral port.
    public func start(port: UInt16) async throws -> UInt16 {
        stop()

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let newListener = try NWListener(using: parameters)
        self.listener = newListener

        let actualPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumeGate = OneShotFlag()

            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let resolvedPort = newListener.port?.rawValue
                    if resumeGate.claim() {
                        if let resolvedPort, resolvedPort > 0 {
                            continuation.resume(returning: resolvedPort)
                        } else {
                            continuation.resume(throwing: AutomationError(.internalError, L10n.tr("无法分配本地监听端口。")))
                        }
                    }
                case let .failed(error):
                    if resumeGate.claim() {
                        continuation.resume(throwing: error)
                    } else {
                        Task { await self?.stop() }
                    }
                case .cancelled:
                    if resumeGate.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                Task { await self?.accept(connection) }
            }

            newListener.start(queue: queue)
        }

        self.boundPort = actualPort
        return actualPort
    }

    public func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        boundPort = nil
        for connection in activeConnections.values {
            connection.cancel()
        }
        activeConnections.removeAll()
    }

    // MARK: - Connection Handling

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        activeConnections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state {
                Task { await self?.removeConnection(id) }
            } else if case .failed = state {
                Task { await self?.removeConnection(id) }
            }
        }
        connection.start(queue: queue)
        Task { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            defer {
                Task { await self.removeConnection(id) }
            }
            let response = await self.readAndHandle(connection)
            await Self.send(response.serialized(), over: connection)
            connection.cancel()
        }
    }

    private func removeConnection(_ id: ObjectIdentifier) {
        activeConnections.removeValue(forKey: id)
    }

    private func readAndHandle(_ connection: NWConnection) async -> HTTPResponse {
        do {
            guard let request = try await Self.readHTTPRequest(from: connection) else {
                return .json(400, "Bad Request", value: ["error": "Malformed HTTP request"])
            }
            return await route(request)
        } catch let error as AutomationError {
            let status: Int
            let reason: String
            switch error.code {
            case .payloadTooLarge: status = 413; reason = "Payload Too Large"
            default: status = 400; reason = "Bad Request"
            }
            return .json(status, reason, value: [
                "ok": false,
                "errorCode": .string(error.code.rawValue),
                "message": .string(error.message)
            ])
        } catch {
            return .json(400, "Bad Request", value: ["error": .string(error.localizedDescription)])
        }
    }

    // MARK: - Routing & Security Validation

    /// Exposed internally for deterministic security/routing unit tests without sockets.
    public func route(_ request: HTTPRequest) async -> HTTPResponse {
        // 1. Strict Origin rejection (DNS rebinding & browser CSRF defense).
        if let origin = request.headers["origin"], !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .json(403, "Forbidden", value: [
                "ok": false,
                "errorCode": "ORIGIN_FORBIDDEN",
                "message": "Cross-origin browser requests to uPic local automation service are forbidden."
            ])
        }

        // 2. Strict Host header validation (DNS rebinding defense).
        if let host = request.headers["host"], !Self.isLoopbackHost(host) {
            return .json(403, "Forbidden", value: [
                "ok": false,
                "errorCode": "HOST_FORBIDDEN",
                "message": "Host header must target localhost or 127.0.0.1."
            ])
        }

        let cleanPath = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path

        // 3. Unauthenticated lightweight health endpoint (never returns user data or tokens).
        if request.method == "GET" && cleanPath == "/v1/health" {
            return .json(200, "OK", value: [
                "ok": true,
                "app": "uPic",
                "version": .string(serverVersion),
                "protocolVersion": .string(AutomationEngine.mcpProtocolVersion)
            ])
        }

        // 4. Mandatory Bearer token verification for every functional endpoint.
        guard verifyBearerToken(headers: request.headers) else {
            return .json(
                401,
                "Unauthorized",
                value: [
                    "ok": false,
                    "errorCode": "UNAUTHORIZED",
                    "message": "Missing or invalid Bearer token."
                ],
                extraHeaders: ["WWW-Authenticate": "Bearer realm=\"uPic\""]
            )
        }

        // 5. MCP Streamable HTTP endpoint (/mcp)
        if cleanPath == "/mcp" {
            switch request.method {
            case "POST":
                return await handleMCPPost(request)
            case "GET":
                return HTTPResponse(
                    statusCode: 405,
                    reasonPhrase: "Method Not Allowed",
                    headers: ["Allow": "POST, DELETE"]
                )
            case "DELETE":
                return HTTPResponse(statusCode: 204, reasonPhrase: "No Content")
            default:
                return HTTPResponse(
                    statusCode: 405,
                    reasonPhrase: "Method Not Allowed",
                    headers: ["Allow": "POST, DELETE"]
                )
            }
        }

        // 6. Local CLI / stdio-bridge binary upload endpoint (/v1/upload)
        if request.method == "POST" && cleanPath == "/v1/upload" {
            return await handleStreamedUpload(request)
        }

        // 7. Local CLI direct tool RPC endpoint (/v1/tools/<toolName>)
        if request.method == "POST" && cleanPath.hasPrefix("/v1/tools/") {
            let toolName = String(cleanPath.dropFirst("/v1/tools/".count))
            return await handleDirectToolCall(toolName: toolName, request: request)
        }

        return .json(404, "Not Found", value: ["ok": false, "message": "Endpoint not found"])
    }

    private func handleMCPPost(_ request: HTTPRequest) async -> HTTPResponse {
        let message: JSONValue
        do {
            message = try JSONDecoder().decode(JSONValue.self, from: request.body)
        } catch {
            return .json(400, "Bad Request", value: [
                "jsonrpc": "2.0",
                "id": .null,
                "error": [
                    "code": -32700,
                    "message": "Parse error: invalid JSON"
                ]
            ])
        }

        let source = request.headers["x-upic-client"]?.isEmpty == false ? request.headers["x-upic-client"]! : "mcp"
        let outcome = await mcpHandler.handleMessage(message, source: source)
        var extraHeaders: [String: String] = [
            "MCP-Protocol-Version": AutomationEngine.mcpProtocolVersion
        ]
        if outcome.isInitialize {
            extraHeaders["Mcp-Session-Id"] = UUID().uuidString.lowercased()
        } else if let sessionID = request.headers["mcp-session-id"], !sessionID.isEmpty {
            extraHeaders["Mcp-Session-Id"] = sessionID
        }

        guard let responseBody = outcome.responseBody else {
            return HTTPResponse(statusCode: 202, reasonPhrase: "Accepted", headers: extraHeaders)
        }
        return .json(200, "OK", value: responseBody, extraHeaders: extraHeaders)
    }

    private func handleDirectToolCall(toolName: String, request: HTTPRequest) async -> HTTPResponse {
        let args: [String: JSONValue]
        if request.body.isEmpty {
            args = [:]
        } else {
            do {
                let decoded = try JSONDecoder().decode(JSONValue.self, from: request.body)
                guard let object = decoded.objectValue else {
                    return .json(400, "Bad Request", value: ["ok": false, "message": "Request body must be a JSON object"])
                }
                args = object
            } catch {
                return .json(400, "Bad Request", value: ["ok": false, "message": "Invalid JSON body"])
            }
        }
        let source = request.headers["x-upic-client"]?.isEmpty == false ? request.headers["x-upic-client"]! : "cli"
        let response = await engine.invoke(tool: toolName, arguments: args, source: source)
        let status = response.isError ? httpStatus(for: response.errorCode) : 200
        return .json(status, status == 200 ? "OK" : "Error", value: [
            "ok": .bool(!response.isError),
            "summary": .string(response.summaryText),
            "result": response.structured
        ])
    }

    private func handleStreamedUpload(_ request: HTTPRequest) async -> HTTPResponse {
        let rawFilename = request.headers["x-upic-filename"]?.removingPercentEncoding
            ?? request.headers["x-upic-filename"]
            ?? "upload.bin"
        let destination = request.headers["x-upic-destination"]?.removingPercentEncoding
            ?? request.headers["x-upic-destination"]
        let formatRaw = request.headers["x-upic-format"]?.lowercased() ?? "app_default"
        guard let format = AutomationLinkFormatOption(rawValue: formatRaw) else {
            return .json(400, "Bad Request", value: ["ok": false, "errorCode": "INVALID_ARGUMENT", "message": "Unsupported link format"])
        }
        let template = request.headers["x-upic-template"]?.removingPercentEncoding
            ?? request.headers["x-upic-template"]
        let copy = request.headers["x-upic-copy"]?.lowercased() == "true" || request.headers["x-upic-copy"] == "1"
        let sourcePathHint = request.headers["x-upic-source-path"]?.removingPercentEncoding
            ?? request.headers["x-upic-source-path"]
        let allowSensitive = request.headers["x-upic-allow-sensitive"]?.lowercased() == "true"
            || request.headers["x-upic-allow-sensitive"] == "1"
        let source = request.headers["x-upic-client"]?.isEmpty == false ? request.headers["x-upic-client"]! : "cli"

        let response = await engine.uploadStreamedFile(
            data: request.body,
            filename: rawFilename,
            sourcePathHint: sourcePathHint,
            destinationHint: destination?.isEmpty == true ? nil : destination,
            format: format,
            customTemplate: template?.isEmpty == true ? nil : template,
            copyToClipboard: copy,
            allowSensitive: allowSensitive,
            source: source
        )
        let status = response.isError ? httpStatus(for: response.errorCode) : 200
        return .json(status, status == 200 ? "OK" : "Error", value: [
            "ok": .bool(!response.isError),
            "summary": .string(response.summaryText),
            "result": response.structured
        ])
    }

    private func verifyBearerToken(headers: [String: String]) -> Bool {
        guard let auth = headers["authorization"] else { return false }
        let prefix = "Bearer "
        guard auth.count > prefix.count,
              auth.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else {
            return false
        }
        let supplied = String(auth.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = engine.store.bearerToken()
        guard !expected.isEmpty else { return false }
        return AutomationStore.constantTimeEquals(supplied, expected)
    }

    public static func isLoopbackHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host == "127.0.0.1" || host == "localhost" || host == "[::1]" {
            return true
        }
        if host.hasPrefix("127.0.0.1:") || host.hasPrefix("localhost:") || host.hasPrefix("[::1]:") {
            let portPart = host.split(separator: ":").last.map(String.init) ?? ""
            return UInt16(portPart) != nil
        }
        return false
    }

    private func httpStatus(for errorCode: AutomationErrorCode?) -> Int {
        switch errorCode {
        case .proRequired: 402
        case .permissionDenied, .pathNotAuthorized, .sensitivePathBlocked: 403
        case .notFound: 404
        case .payloadTooLarge: 413
        case .invalidArgument, .destinationNotReady: 400
        case .remoteDeleteCancelled: 409
        case .uploadFailed, .libraryUnavailable, .internalError, nil: 500
        }
    }

    // MARK: - Low-level HTTP/1.1 Framing over NWConnection

    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
    private static let maxHeaderBytes = 64 * 1024
    private static let maxBodyBytes = AutomationEngine.maxStreamedUploadBytes + 1024 * 1024

    private static func readHTTPRequest(from connection: NWConnection) async throws -> HTTPRequest? {
        var buffer = Data()
        var headerEndRange: Range<Data.Index>?

        while headerEndRange == nil {
            let chunk = try await receiveChunk(from: connection, maxLength: 65536)
            if chunk.isEmpty {
                return nil
            }
            buffer.append(chunk)
            if let range = buffer.range(of: headerDelimiter) {
                headerEndRange = range
                break
            }
            if buffer.count > maxHeaderBytes {
                throw AutomationError(.payloadTooLarge, L10n.tr("请求头过大。"))
            }
        }

        guard let headerRange = headerEndRange else { return nil }
        let headerData = buffer[..<headerRange.lowerBound]
        var bodyData = Data(buffer[headerRange.upperBound...])

        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return nil
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                headers[key] = value
            }
        }

        if let expect = headers["expect"], expect.lowercased().contains("100-continue") {
            await send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), over: connection)
        }

        let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
        if isChunked {
            let decoded = try await readChunkedBody(initial: bodyData, connection: connection)
            return HTTPRequest(method: method, path: path, headers: headers, body: decoded)
        }

        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        if contentLength < 0 || contentLength > maxBodyBytes {
            throw AutomationError(.payloadTooLarge, L10n.tr("请求体超出大小限制。"))
        }

        while bodyData.count < contentLength {
            let remaining = contentLength - bodyData.count
            let chunk = try await receiveBodyBytes(from: connection, maxLength: min(remaining, 256 * 1024))
            bodyData.append(chunk)
        }

        if bodyData.count > contentLength {
            bodyData = bodyData.prefix(contentLength)
        }

        return HTTPRequest(method: method, path: path, headers: headers, body: bodyData)
    }

    private static func receiveBodyBytes(from connection: NWConnection, maxLength: Int = 65536) async throws -> Data {
        let bytes = try await receiveChunk(from: connection, maxLength: maxLength)
        guard !bytes.isEmpty else {
            throw AutomationError(.invalidArgument, L10n.tr("请求体不完整。"))
        }
        return bytes
    }

    private static func readChunkedBody(initial: Data, connection: NWConnection) async throws -> Data {
        var raw = initial
        var output = Data()
        let crlf = Data([0x0D, 0x0A])
        let invalidChunk = AutomationError(.invalidArgument, L10n.tr("分块请求格式无效。"))

        while true {
            while raw.range(of: crlf) == nil {
                guard raw.count <= maxHeaderBytes else { throw invalidChunk }
                raw.append(try await receiveBodyBytes(from: connection))
            }
            guard let lineEnd = raw.range(of: crlf) else { throw invalidChunk }
            let sizeLine = String(decoding: raw[..<lineEnd.lowerBound], as: UTF8.self)
                .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let chunkSize = Int(sizeLine, radix: 16), chunkSize >= 0 else { throw invalidChunk }
            raw.removeSubrange(..<lineEnd.upperBound)
            if chunkSize == 0 {
                // The last chunk still requires a blank line after any trailers.
                while !raw.starts(with: crlf) && raw.range(of: headerDelimiter) == nil {
                    guard raw.count <= maxHeaderBytes else { throw invalidChunk }
                    raw.append(try await receiveBodyBytes(from: connection))
                }
                return output
            }
            guard chunkSize <= maxBodyBytes - output.count else {
                throw AutomationError(.payloadTooLarge, L10n.tr("请求体超出大小限制。"))
            }
            while raw.count < chunkSize + crlf.count {
                raw.append(try await receiveBodyBytes(from: connection))
            }
            guard raw.dropFirst(chunkSize).starts(with: crlf) else { throw invalidChunk }
            output.append(raw.prefix(chunkSize))
            raw.removeFirst(chunkSize + crlf.count)
        }
    }

    private static func receiveChunk(from connection: NWConnection, maxLength: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: max(1, maxLength)) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    private static func send(_ data: Data, over connection: NWConnection) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: data, completion: .contentProcessed { _ in
                continuation.resume()
            })
        }
    }
}

private final class OneShotFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }
}
