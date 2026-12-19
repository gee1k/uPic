import Darwin
import Foundation
import Network
import Synchronization
import Testing
import UPicDomain
@testable import UPicAutomation

// MARK: - Deterministic In-Memory Test Backend

actor MockAutomationBackend: AutomationBackend {
    var canUpload = true
    var isPro = true
    var defaultDestinationID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    var defaultLinkFormat = "url"
    var uploadedCallCount = 0
    var failFilenames: Set<String> = []
    var deletedRecords: [(UUID, Bool, Bool)] = []
    var destinations: [AutomationDestinationSummary]
    var records: [AutomationHistoryRecordSummary]

    init() {
        let primaryID = "11111111-1111-1111-1111-111111111111"
        let secondaryID = "22222222-2222-2222-2222-222222222222"
        self.destinations = [
            AutomationDestinationSummary(
                id: primaryID,
                name: "Blog R2",
                serviceName: "Cloudflare R2",
                pluginID: "com.svend.uPic.plugin.s3",
                isDefault: true,
                isReady: true,
                readinessIssue: nil,
                supportsRemoteDelete: true,
                supportsCustomNaming: true,
                urlSuffix: "?w=1200",
                imageProcessingSummary: "WebP 85%"
            ),
            AutomationDestinationSummary(
                id: secondaryID,
                name: "Work OSS",
                serviceName: "Alibaba Cloud OSS",
                pluginID: "com.svend.uPic.plugin.oss",
                isDefault: false,
                isReady: true,
                readinessIssue: nil,
                supportsRemoteDelete: true,
                supportsCustomNaming: true,
                urlSuffix: "",
                imageProcessingSummary: nil
            )
        ]
        self.records = [
            AutomationHistoryRecordSummary(
                id: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
                filename: "architecture-diagram.png",
                url: "https://cdn.example.invalid/architecture-diagram.png",
                formattedLink: "https://cdn.example.invalid/architecture-diagram.png",
                mimeType: "image/png",
                byteCount: 12000,
                originalByteCount: 24000,
                uploadedByteCount: 12000,
                destinationID: primaryID,
                destinationName: "Blog R2",
                pluginID: "com.svend.uPic.plugin.s3",
                canDeleteRemote: true,
                createdAt: Date(timeIntervalSince1970: 1_760_000_000)
            )
        ]
    }

    func setFailFilenames(_ names: Set<String>) { failFilenames = names }
    func setCanUpload(_ allowed: Bool) { canUpload = allowed; isPro = allowed }

    func statusSnapshot() async throws -> AutomationBackendStatus {
        let currentDefault = destinations.first { $0.id.lowercased() == defaultDestinationID.uuidString.lowercased() }
        return AutomationBackendStatus(
            appVersion: "2.0.0",
            canUpload: canUpload,
            isPro: isPro,
            remainingTrialDays: isPro ? 0 : 7,
            entitlementStatus: isPro ? "uPic Pro" : "Trial",
            defaultDestinationID: currentDefault?.id,
            defaultDestinationName: currentDefault?.name,
            defaultLinkFormat: defaultLinkFormat,
            encodeURLPath: false,
            destinationCount: destinations.count,
            historyCount: records.count
        )
    }

    func listDestinations() async throws -> [AutomationDestinationSummary] {
        destinations
    }

    func searchHistory(
        query: String?,
        destinationHint: String?,
        fileType: AutomationHistoryFileType,
        order: AutomationHistoryOrder,
        limit: Int,
        offset: Int
    ) async throws -> AutomationHistorySearchResult {
        var filtered = records
        if let query, !query.isEmpty {
            filtered = filtered.filter { $0.filename.localizedStandardContains(query) || $0.destinationName.localizedStandardContains(query) }
        }
        if let destinationHint, !destinationHint.isEmpty {
            filtered = filtered.filter { $0.destinationID.caseInsensitiveCompare(destinationHint) == .orderedSame || $0.destinationName == destinationHint }
        }
        if fileType == .images {
            filtered = filtered.filter { $0.mimeType.hasPrefix("image/") }
        }
        let slice = Array(filtered.dropFirst(offset).prefix(limit))
        return AutomationHistorySearchResult(total: filtered.count, offset: offset, limit: limit, records: slice)
    }

    func formatLinks(
        urls: [String],
        filenames: [String],
        recordIDs: [UUID],
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        destinationHint: String?
    ) async throws -> AutomationFormatResult {
        let resolvedFormat: OutputFormat = switch format {
        case .appDefault, .url: .url
        case .markdown: .markdown
        case .html: .html
        case .custom: .custom
        }
        var items: [AutomationFormatItem] = []
        for (idx, url) in urls.enumerated() {
            let name = idx < filenames.count ? filenames[idx] : URL(string: url)?.lastPathComponent ?? "file"
            let formatted = resolvedFormat.render(url: url, filename: name, template: customTemplate ?? "{url}")
            items.append(AutomationFormatItem(url: url, filename: name, formatted: formatted))
        }
        for id in recordIDs {
            if let record = records.first(where: { $0.id.lowercased() == id.uuidString.lowercased() }) {
                let formatted = resolvedFormat.render(url: record.url, filename: record.filename, template: customTemplate ?? "{url}")
                items.append(AutomationFormatItem(url: record.url, filename: record.filename, formatted: formatted, recordID: record.id))
            }
        }
        return AutomationFormatResult(linkFormat: resolvedFormat.rawValue, items: items)
    }

    func uploadStagedFiles(
        _ inputs: [AutomationStagedInput],
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult {
        guard canUpload else {
            throw AutomationError(.proRequired, "Pro required")
        }
        uploadedCallCount += 1
        let target = resolveDestination(destinationHint)
        let resolvedFormat: OutputFormat = switch format {
        case .appDefault, .url: .url
        case .markdown: .markdown
        case .html: .html
        case .custom: .custom
        }
        var items: [AutomationUploadItemResult] = []
        for input in inputs {
            if failFilenames.contains(input.filename) {
                items.append(
                    AutomationUploadItemResult(
                        input: input.displayPath,
                        filename: input.filename,
                        status: "failed",
                        destinationID: target.id,
                        destinationName: target.name,
                        errorCode: AutomationErrorCode.uploadFailed.rawValue,
                        errorMessage: "Simulated storage error"
                    )
                )
            } else {
                let rawURL = "https://cdn.example.invalid/\(input.filename)"
                let formatted = resolvedFormat.render(url: rawURL, filename: input.filename, template: customTemplate ?? "{url}", urlSuffix: target.urlSuffix)
                let size = (try? FileManager.default.attributesOfItem(atPath: input.localURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                items.append(
                    AutomationUploadItemResult(
                        input: input.displayPath,
                        filename: input.filename,
                        status: "succeeded",
                        recordID: UUID().uuidString.lowercased(),
                        url: rawURL,
                        formattedLink: formatted,
                        mimeType: "application/octet-stream",
                        originalByteCount: size,
                        uploadedByteCount: size,
                        destinationID: target.id,
                        destinationName: target.name
                    )
                )
            }
        }
        return AutomationUploadBatchResult(
            destinationID: target.id,
            destinationName: target.name,
            linkFormat: resolvedFormat.rawValue,
            copiedToClipboard: copyToClipboard,
            items: items
        )
    }

    func uploadRemoteURLs(
        _ urls: [URL],
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult {
        guard canUpload else { throw AutomationError(.proRequired, "Pro required") }
        let target = resolveDestination(destinationHint)
        let items = urls.map { url in
            let filename = url.lastPathComponent.isEmpty ? "remote.png" : url.lastPathComponent
            let hosted = "https://cdn.example.invalid/rehost/\(filename)"
            return AutomationUploadItemResult(
                input: url.absoluteString,
                filename: filename,
                status: "succeeded",
                recordID: UUID().uuidString.lowercased(),
                url: hosted,
                formattedLink: hosted,
                destinationID: target.id,
                destinationName: target.name
            )
        }
        return AutomationUploadBatchResult(
            destinationID: target.id,
            destinationName: target.name,
            linkFormat: format.rawValue,
            copiedToClipboard: copyToClipboard,
            items: items
        )
    }

    func uploadClipboard(
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult {
        guard canUpload else { throw AutomationError(.proRequired, "Pro required") }
        let target = resolveDestination(destinationHint)
        let item = AutomationUploadItemResult(
            input: "clipboard",
            filename: "clipboard.png",
            status: "succeeded",
            recordID: UUID().uuidString.lowercased(),
            url: "https://cdn.example.invalid/clipboard.png",
            formattedLink: "https://cdn.example.invalid/clipboard.png",
            destinationID: target.id,
            destinationName: target.name
        )
        return AutomationUploadBatchResult(
            destinationID: target.id,
            destinationName: target.name,
            linkFormat: format.rawValue,
            copiedToClipboard: copyToClipboard,
            items: [item]
        )
    }

    func setDefaultDestination(
        destinationHint: String?,
        defaultLinkFormat: AutomationLinkFormatOption?
    ) async throws -> AutomationSetDefaultResult {
        if let destinationHint {
            let target = resolveDestination(destinationHint)
            if let uuid = UUID(uuidString: target.id) {
                defaultDestinationID = uuid
            }
        }
        if let defaultLinkFormat {
            self.defaultLinkFormat = defaultLinkFormat.rawValue
        }
        let current = destinations.first { $0.id.lowercased() == defaultDestinationID.uuidString.lowercased() }
        return AutomationSetDefaultResult(
            defaultDestinationID: current?.id,
            defaultDestinationName: current?.name,
            defaultLinkFormat: self.defaultLinkFormat
        )
    }

    func reuploadRecord(
        recordID: UUID,
        destinationHint: String,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadItemResult {
        guard canUpload else { throw AutomationError(.proRequired, "Pro required") }
        let target = resolveDestination(destinationHint)
        return AutomationUploadItemResult(
            input: recordID.uuidString.lowercased(),
            filename: "architecture-diagram.png",
            status: "succeeded",
            recordID: UUID().uuidString.lowercased(),
            url: "https://oss.example.invalid/architecture-diagram.png",
            formattedLink: "https://oss.example.invalid/architecture-diagram.png",
            destinationID: target.id,
            destinationName: target.name
        )
    }

    func deleteHistoryRecord(
        recordID: UUID,
        alsoDeleteRemote: Bool,
        requireUserConfirmation: Bool
    ) async throws -> AutomationDeleteResult {
        deletedRecords.append((recordID, alsoDeleteRemote, requireUserConfirmation))
        return AutomationDeleteResult(
            recordID: recordID.uuidString.lowercased(),
            deletedLocalRecord: true,
            deletedRemoteObject: alsoDeleteRemote
        )
    }

    private func resolveDestination(_ hint: String?) -> AutomationDestinationSummary {
        if let hint, !hint.isEmpty,
           let match = destinations.first(where: { $0.id.caseInsensitiveCompare(hint) == .orderedSame || $0.name == hint }) {
            return match
        }
        return destinations.first { $0.id.lowercased() == defaultDestinationID.uuidString.lowercased() } ?? destinations[0]
    }
}

// MARK: - Test Suite

struct UPicAutomationTests {
    private func makeTestEnvironment() throws -> (tempDir: URL, store: AutomationStore, backend: MockAutomationBackend, engine: AutomationEngine) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("upic-automation-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let store = AutomationStore(
            directory: tempDir.appendingPathComponent("store", isDirectory: true),
            connectionFileURL: tempDir.appendingPathComponent("group/connection.json")
        )
        let bookmarkOps = BookmarkOperations(
            create: { Data($0.path.utf8) },
            resolve: { BookmarkOperations.Resolved(url: URL(fileURLWithPath: String(decoding: $0, as: UTF8.self)), stale: false) },
            start: { _ in true },
            stop: { _ in }
        )
        let backend = MockAutomationBackend()
        let engine = AutomationEngine(
            store: store,
            backend: backend,
            folderAccess: AuthorizedFolderAccess(operations: bookmarkOps)
        )
        return (tempDir, store, backend, engine)
    }

    @Test func sensitivePathGuardBlocksCredentialsAndAllowsSafeAssets() {
        let blocked = [
            "/Users/alice/.ssh/id_rsa",
            "/Users/alice/.aws/credentials",
            "/Users/alice/project/.env",
            "/Users/alice/project/.env.production",
            "/Users/alice/certs/server.pem",
            "/Users/alice/certs/signing.p12",
            "/Users/alice/Library/Keychains/login.keychain-db",
            "/etc/passwd",
            ".npmrc"
        ]
        for path in blocked {
            #expect(SensitivePathGuard.blockedReason(for: path) != nil, "Expected \(path) to be blocked")
        }

        let allowed = [
            "/Users/alice/blog/hero-banner.png",
            "/Users/alice/blog/architecture.svg",
            "/Users/alice/project/.env.example",
            "/Users/alice/project/.env.sample",
            "/Users/alice/Documents/release-notes.pdf"
        ]
        for path in allowed {
            #expect(SensitivePathGuard.blockedReason(for: path) == nil, "Expected \(path) to be allowed")
        }
    }

    #if os(macOS)
    @Test func tildeUsesAccountHomeAndOnlyExpandsTheLeadingComponent() throws {
        let directory = try #require(getpwuid(getuid())?.pointee.pw_dir)
        let home = String(cString: directory)
        #expect(AuthorizedFolderAccess.expandHome("~") == home)
        #expect(AuthorizedFolderAccess.expandHome("~/My Files/shot.png") == home + "/My Files/shot.png")
        #expect(AuthorizedFolderAccess.expandHome("/tmp/~/shot.png") == "/tmp/~/shot.png")
        #expect(AuthorizedFolderAccess.expandHome("~someone/file") == "~someone/file")
    }
    #endif

    @Test func folderScopesAreBalancedForSkippedFoldersAndSuccessfulLeases() throws {
        let env = try makeTestEnvironment()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }
        let file = env.tempDir.appendingPathComponent("image.png")
        try Data([1]).write(to: file)
        let events = Mutex<[String]>([])
        let access = AuthorizedFolderAccess(operations: BookmarkOperations(
            create: { Data($0.path.utf8) },
            resolve: { .init(url: URL(filePath: String(decoding: $0, as: UTF8.self)), stale: false) },
            start: { url in events.withLock { $0.append("start " + url.path) }; return true },
            stop: { url in events.withLock { $0.append("stop " + url.path) } }
        ))
        // A stale bookmark can resolve to root despite a more specific saved path.
        let stale = AutomationAuthorizedFolder(path: file.path, displayName: "Root", bookmarkData: Data("/".utf8))
        let valid = AutomationAuthorizedFolder(path: env.tempDir.path, displayName: "Temp", bookmarkData: Data(env.tempDir.path.utf8))
        let lease = try access.acquireReadLease(for: file.path, folders: [valid, stale])
        #expect(events.withLock { $0 } == ["start /", "stop /", "start " + env.tempDir.path])
        lease.release()
        lease.release()
        #expect(events.withLock { $0 } == ["start /", "stop /", "start " + env.tempDir.path, "stop " + env.tempDir.path])
    }

    @Test func authorizedFolderAccessEnforcesScopeAndBlocksSymlinkEscape() throws {
        let env = try makeTestEnvironment()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let allowedDir = env.tempDir.appendingPathComponent("blog", isDirectory: true)
        let outsideDir = env.tempDir.appendingPathComponent("private", isDirectory: true)
        try FileManager.default.createDirectory(at: allowedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let goodImage = allowedDir.appendingPathComponent("shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: goodImage)

        let outsideSecret = outsideDir.appendingPathComponent("notes.txt")
        try Data("secret".utf8).write(to: outsideSecret)

        let escapeLink = allowedDir.appendingPathComponent("escape.png")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideSecret)

        let envFile = allowedDir.appendingPathComponent(".env")
        try Data("TOKEN=123".utf8).write(to: envFile)

        let folderRecord = try env.engine.folderAccess.makeFolderRecord(for: allowedDir)
        let folders = [folderRecord]

        // Root directory cannot be authorized.
        #expect(throws: AutomationError.self) {
            _ = try env.engine.folderAccess.makeFolderRecord(for: URL(fileURLWithPath: "/"))
        }

        // Valid regular file inside authorized folder succeeds.
        let lease = try env.engine.folderAccess.acquireReadLease(for: goodImage.path, folders: folders)
        #expect(lease.filename == "shot.png")
        lease.release()

        // File outside authorized folder fails with PATH_NOT_AUTHORIZED.
        do {
            _ = try env.engine.folderAccess.acquireReadLease(for: outsideSecret.path, folders: folders)
            Issue.record("Expected outside path to fail")
        } catch let error as AutomationError {
            #expect(error.code == .pathNotAuthorized)
        }

        // Symlink inside authorized folder pointing outside is blocked.
        do {
            _ = try env.engine.folderAccess.acquireReadLease(for: escapeLink.path, folders: folders)
            Issue.record("Expected symlink escape to fail")
        } catch let error as AutomationError {
            #expect(error.code == .pathNotAuthorized)
        }

        // Sensitive .env file inside authorized folder is STILL blocked.
        do {
            _ = try env.engine.folderAccess.acquireReadLease(for: envFile.path, folders: folders)
            Issue.record("Expected .env file to be blocked even inside authorized folder")
        } catch let error as AutomationError {
            #expect(error.code == .sensitivePathBlocked)
        }
    }

    @Test func uploadFilesPreservesPartialSuccessesInExactOrder() async throws {
        let env = try makeTestEnvironment()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let allowedDir = env.tempDir.appendingPathComponent("docs", isDirectory: true)
        let outsideDir = env.tempDir.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: allowedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let first = allowedDir.appendingPathComponent("first.png")
        let second = outsideDir.appendingPathComponent("unauthorized.png")
        let third = allowedDir.appendingPathComponent("third.png")
        try Data("1".utf8).write(to: first)
        try Data("2".utf8).write(to: second)
        try Data("3".utf8).write(to: third)

        let folderRecord = try env.engine.folderAccess.makeFolderRecord(for: allowedDir)
        _ = try env.store.addAuthorizedFolder(folderRecord)

        let response = await env.engine.invoke(
            tool: "upload_files",
            arguments: [
                "paths": [.string(first.path), .string(second.path), .string(third.path)],
                "link_format": "markdown"
            ]
        )

        #expect(!response.isError)
        let items = response.structured.objectValue?["items"]?.arrayValue ?? []
        #expect(items.count == 3)
        #expect(items[0].objectValue?["status"]?.stringValue == "succeeded")
        #expect(items[0].objectValue?["formattedLink"]?.stringValue?.contains("![first.png]") == true)
        #expect(items[1].objectValue?["status"]?.stringValue == "failed")
        #expect(items[1].objectValue?["errorCode"]?.stringValue == "PATH_NOT_AUTHORIZED")
        #expect(items[2].objectValue?["status"]?.stringValue == "succeeded")
        #expect(items[2].objectValue?["formattedLink"]?.stringValue?.contains("![third.png]") == true)
    }

    @Test func permissionTiersEnforceOptInDefaults() async throws {
        let env = try makeTestEnvironment()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        // Default permissions deny clipboard, config mutation, and deletion.
        let clipDenied = await env.engine.invoke(tool: "upload_clipboard", arguments: [:])
        #expect(clipDenied.errorCode == .permissionDenied)

        let defaultDenied = await env.engine.invoke(tool: "set_default_destination", arguments: ["destination": "Work OSS"])
        #expect(defaultDenied.errorCode == .permissionDenied)

        let deleteDenied = await env.engine.invoke(
            tool: "delete_history_record",
            arguments: ["record_id": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"]
        )
        #expect(deleteDenied.errorCode == .permissionDenied)

        // Enable history deletion without remote deletion.
        var config = env.store.configuration()
        config.permissions.allowClipboardUpload = true
        config.permissions.allowConfigurationMutation = true
        config.permissions.allowHistoryDeletion = true
        config.permissions.allowRemoteDeletion = false
        try env.store.saveConfiguration(config)

        let clipAllowed = await env.engine.invoke(tool: "upload_clipboard", arguments: [:])
        #expect(!clipAllowed.isError)

        let defaultAllowed = await env.engine.invoke(tool: "set_default_destination", arguments: ["destination": "Work OSS"])
        #expect(!defaultAllowed.isError)

        let remoteStillDenied = await env.engine.invoke(
            tool: "delete_history_record",
            arguments: ["record_id": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "also_delete_remote": true]
        )
        #expect(remoteStillDenied.errorCode == .permissionDenied)

        let localAllowed = await env.engine.invoke(
            tool: "delete_history_record",
            arguments: ["record_id": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "also_delete_remote": false]
        )
        #expect(!localAllowed.isError)
    }

    @Test(.timeLimit(.minutes(1)))
    func loopbackRejectsPrematureEOFBeforeDispatchingUploads() async throws {
        let env = try makeTestEnvironment()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }
        let server = LoopbackHTTPServer(engine: env.engine)
        let port = try await server.start(port: 0)
        defer { Task { await server.stop() } }

        func upload(_ framing: String, _ body: String) async throws -> String {
            let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            connection.start(queue: .global())
            defer { connection.cancel() }
            let headers = "POST /v1/upload HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer \(env.store.bearerToken())\r\n"
            let request = Data((headers + framing + "\r\n\r\n" + body).utf8)
            // Half-close the write side to exercise real EOF while retaining the HTTP response.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: request, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed {
                    if let error = $0 { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                })
            }
            let response: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 12, maximumLength: 4096) { data, _, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            }
            return String(decoding: response, as: UTF8.self)
        }

        let chunked = "Transfer-Encoding: chunked"
        #expect(try await upload("Content-Length: 4", "abc").hasPrefix("HTTP/1.1 400"))
        for body in ["4\r\nabc", "3\r\nabc\r", "3\r\nabc\r\n", "3\r\nabc\r\n0\r\n", "3\r\nabcXY0\r\n\r\n"] {
            #expect(try await upload(chunked, body).hasPrefix("HTTP/1.1 400"))
        }
        #expect(await env.backend.uploadedCallCount == 0)
        #expect(try await upload("Content-Length: 3", "abc").hasPrefix("HTTP/1.1 200"))
        #expect(try await upload(chunked, "1\r\na\r\n2\r\nbc\r\n0\r\n\r\n").hasPrefix("HTTP/1.1 200"))
        #expect(await env.backend.uploadedCallCount == 2)
    }

    @Test func mcpProtocolAndLoopbackSecurityEndToEnd() async throws {
        let env = try makeTestEnvironment()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let server = LoopbackHTTPServer(engine: env.engine, serverVersion: "2.0.0")
        let port = try await server.start(port: 0)
        defer { Task { await server.stop() } }

        let token = env.store.bearerToken()
        #expect(token.hasPrefix("upic_mcp_"))

        // 1. Health endpoint works without exposing token.
        let healthURL = URL(string: "http://127.0.0.1:\(port)/v1/health")!
        let (healthData, healthResp) = try await URLSession.shared.data(from: healthURL)
        #expect((healthResp as? HTTPURLResponse)?.statusCode == 200)
        let healthBody = String(decoding: healthData, as: UTF8.self)
        #expect(healthBody.contains("\"uPic\""))
        #expect(!healthBody.contains(token))

        // 2. Unauthorized /mcp call returns 401.
        let mcpURL = URL(string: "http://127.0.0.1:\(port)/mcp")!
        var unauthReq = URLRequest(url: mcpURL)
        unauthReq.httpMethod = "POST"
        unauthReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}".utf8)
        let (_, unauthResp) = try await URLSession.shared.data(for: unauthReq)
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        // 3. Cross-origin browser request is blocked with 403 even with valid token!
        var evilOriginReq = URLRequest(url: mcpURL)
        evilOriginReq.httpMethod = "POST"
        evilOriginReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        evilOriginReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        evilOriginReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}".utf8)
        let (_, evilOriginResp) = try await URLSession.shared.data(for: evilOriginReq)
        #expect((evilOriginResp as? HTTPURLResponse)?.statusCode == 403)

        // 4. Spoofed Host header is rejected by routing layer (DNS rebinding protection).
        let spoofedHost = await server.route(
            LoopbackHTTPServer.HTTPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["host": "attacker.example:\(port)", "authorization": "Bearer \(token)"],
                body: Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}".utf8)
            )
        )
        #expect(spoofedHost.statusCode == 403)

        // 5. MCP initialize + tools/list + tools/call (upload_content SVG) over live localhost TCP.
        var initReq = URLRequest(url: mcpURL)
        initReq.httpMethod = "POST"
        initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        initReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        initReq.httpBody = Data("""
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test","version":"1.0"},"capabilities":{}}}
        """.utf8)
        let (initData, initResp) = try await URLSession.shared.data(for: initReq)
        let initHTTP = try #require(initResp as? HTTPURLResponse)
        #expect(initHTTP.statusCode == 200)
        #expect(initHTTP.value(forHTTPHeaderField: "Mcp-Session-Id")?.isEmpty == false)
        let initJSON = try JSONDecoder().decode(JSONValue.self, from: initData)
        #expect(initJSON.objectValue?["result"]?.objectValue?["protocolVersion"]?.stringValue == "2025-11-25")

        var listReq = URLRequest(url: mcpURL)
        listReq.httpMethod = "POST"
        listReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        listReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}".utf8)
        let (listData, _) = try await URLSession.shared.data(for: listReq)
        let listJSON = try JSONDecoder().decode(JSONValue.self, from: listData)
        let tools = listJSON.objectValue?["result"]?.objectValue?["tools"]?.arrayValue ?? []
        #expect(tools.count == 11)

        var contentReq = URLRequest(url: mcpURL)
        contentReq.httpMethod = "POST"
        contentReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        contentReq.httpBody = Data("""
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"upload_content","arguments":{"filename":"diagram.svg","content_text":"<svg></svg>","link_format":"markdown"}}}
        """.utf8)
        let (contentData, _) = try await URLSession.shared.data(for: contentReq)
        let contentJSON = try JSONDecoder().decode(JSONValue.self, from: contentData)
        let callResult = contentJSON.objectValue?["result"]?.objectValue
        #expect(callResult?["isError"]?.boolValue == false)
        #expect(callResult?["structuredContent"]?.objectValue?["succeededCount"]?.intValue == 1)

        // 6. CLI binary upload (/v1/upload) with UTF-8 percent-encoded filename.
        let uploadURL = URL(string: "http://127.0.0.1:\(port)/v1/upload")!
        var streamReq = URLRequest(url: uploadURL)
        streamReq.httpMethod = "POST"
        streamReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let encodedName = "测试截图.png".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        streamReq.setValue(encodedName, forHTTPHeaderField: "X-UPic-Filename")
        streamReq.setValue("url", forHTTPHeaderField: "X-UPic-Format")
        streamReq.httpBody = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let (streamData, streamResp) = try await URLSession.shared.data(for: streamReq)
        #expect((streamResp as? HTTPURLResponse)?.statusCode == 200)
        let streamJSON = try JSONDecoder().decode(JSONValue.self, from: streamData)
        #expect(streamJSON.objectValue?["ok"]?.boolValue == true)
        #expect(streamJSON.objectValue?["summary"]?.stringValue?.contains("测试截图.png") == true)

        // 7. Token rotation takes effect immediately without restarting the server.
        let newToken = try env.store.rotateBearerToken()
        #expect(newToken != token)
        var oldTokenReq = URLRequest(url: mcpURL)
        oldTokenReq.httpMethod = "POST"
        oldTokenReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        oldTokenReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"ping\"}".utf8)
        let (_, oldTokenResp) = try await URLSession.shared.data(for: oldTokenReq)
        #expect((oldTokenResp as? HTTPURLResponse)?.statusCode == 401)

        var newTokenReq = URLRequest(url: mcpURL)
        newTokenReq.httpMethod = "POST"
        newTokenReq.setValue("Bearer \(newToken)", forHTTPHeaderField: "Authorization")
        newTokenReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\"}".utf8)
        let (_, newTokenResp) = try await URLSession.shared.data(for: newTokenReq)
        #expect((newTokenResp as? HTTPURLResponse)?.statusCode == 200)

        // 8. Audit log captured all tool calls & binary stream upload.
        #expect(env.store.auditEntries().count >= 2)
    }

    @Test func clientConfigGeneratorProducesValidSnippetsAndSkill() {
        let port: UInt16 = 27419
        let token = "upic_mcp_testtoken"
        for preset in AutomationClientPreset.allCases {
            // CLI (stdio) transport is supported by every MCP client preset.
            let stdioSnippet = ClientConfigGenerator.snippet(
                for: preset,
                transport: .cliStdio,
                port: port,
                token: token
            )
            #expect(stdioSnippet.transport == .cliStdio)
            #expect(!stdioSnippet.title.isEmpty)
            #expect(stdioSnippet.code.contains("upic"))
            #expect(stdioSnippet.code.contains("mcp"))
            #expect(stdioSnippet.code.contains("UPIC_MCP_URL"))
            #expect(stdioSnippet.code.contains(token))
            #expect(stdioSnippet.alternateCode?.contains("@upic/mcp") == true)
            #expect(stdioSnippet.alternateCode?.contains(token) == true)

            // Streamable HTTP transport is supported by every preset except Claude Desktop local JSON.
            let httpSnippet = ClientConfigGenerator.snippet(
                for: preset,
                transport: .streamableHTTP,
                port: port,
                token: token
            )
            if preset.supportsHTTP {
                #expect(httpSnippet.transport == .streamableHTTP)
                #expect(httpSnippet.code.contains("127.0.0.1:\(port)/mcp"))
                #expect(httpSnippet.code.contains(token))
            } else {
                #expect(preset == .claudeDesktop)
                #expect(httpSnippet.transport == .cliStdio)
                #expect(httpSnippet.code.contains("upic"))
                #expect(httpSnippet.code.contains(token))
            }
        }
        #expect(ClientConfigGenerator.loginCommand(port: 27419, token: token) == "upic login --token \(token)")
        #expect(ClientConfigGenerator.loginCommand(port: 28000, token: token) == "upic login --port 28000 --token \(token)")
        let skill = ClientConfigGenerator.agentSkillMarkdown()
        #expect(skill.contains("name: upic"))
        #expect(skill.contains("upload_files"))
        #expect(skill.contains("upic upload"))
        #expect(skill.contains("upic login"))
    }
}
