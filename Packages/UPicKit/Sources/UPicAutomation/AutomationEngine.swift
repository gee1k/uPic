import Foundation
import UPicDomain
import UPicEngine
import UPicLocalization

/// Unified execution engine shared by the built-in MCP Server (`/mcp`) and the
/// local CLI / HTTP endpoints (`/v1/tools/*`, `/v1/upload`).
public final class AutomationEngine: Sendable {
    public static let mcpProtocolVersion = "2025-11-25"
    public static let maxInlineContentBytes = 20 * 1024 * 1024 // 20 MiB
    public static let maxStreamedUploadBytes = 200 * 1024 * 1024 // 200 MiB

    public let store: AutomationStore
    public let backend: any AutomationBackend
    public let folderAccess: AuthorizedFolderAccess
    private let onAuditUpdated: (@Sendable () -> Void)?

    public init(
        store: AutomationStore,
        backend: any AutomationBackend,
        folderAccess: AuthorizedFolderAccess = AuthorizedFolderAccess(),
        onAuditUpdated: (@Sendable () -> Void)? = nil
    ) {
        self.store = store
        self.backend = backend
        self.folderAccess = folderAccess
        self.onAuditUpdated = onAuditUpdated
    }

    public func invoke(
        tool: String,
        arguments: [String: JSONValue],
        source: String = "mcp"
    ) async -> AutomationToolResponse {
        let start = ContinuousClock.now
        let summaryHint = summarizeInvocation(tool: tool, arguments: arguments)
        let response: AutomationToolResponse
        do {
            response = try await dispatch(tool: tool, arguments: arguments)
        } catch let error as AutomationError {
            response = .error(error)
        } catch {
            response = .error(AutomationError(.internalError, error.localizedDescription))
        }

        let elapsed = start.duration(to: .now)
        let ms = max(0, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
        store.appendAuditEntry(
            AutomationAuditEntry(
                source: source,
                tool: tool,
                summary: summaryHint,
                succeeded: !response.isError,
                errorCode: response.errorCode?.rawValue,
                durationMs: ms
            )
        )
        onAuditUpdated?()
        return response
    }

    /// Handles raw binary upload streamed from the companion `upic` CLI or
    /// `stdio` MCP bridge so arbitrary user files outside the app sandbox can
    /// still run through uPic's full native upload pipeline.
    public func uploadStreamedFile(
        data: Data,
        filename: String,
        sourcePathHint: String?,
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool,
        allowSensitive: Bool = false,
        source: String = "cli"
    ) async -> AutomationToolResponse {
        let start = ContinuousClock.now
        let cleanFilename = sanitizeFilename(filename)
        let displayInput = sourcePathHint?.isEmpty == false ? sourcePathHint! : cleanFilename
        let response: AutomationToolResponse
        do {
            guard !data.isEmpty else {
                throw AutomationError(.invalidArgument, L10n.tr("上传内容为空。"))
            }
            guard data.count <= Self.maxStreamedUploadBytes else {
                throw AutomationError(.payloadTooLarge, L10n.tr("单个流式上传文件不能超过 200 MB。"))
            }
            if !allowSensitive {
                if let sourcePathHint, let reason = SensitivePathGuard.blockedReason(for: sourcePathHint) {
                    throw AutomationError(.sensitivePathBlocked, reason)
                }
                if let reason = SensitivePathGuard.blockedReason(for: cleanFilename) {
                    throw AutomationError(.sensitivePathBlocked, reason)
                }
            }
            let stagedURL = try await TemporaryUploadFiles.write(data, filename: cleanFilename)
            defer { TemporaryUploadFiles.cleanUp([stagedURL]) }
            let input = AutomationStagedInput(
                displayPath: displayInput,
                filename: cleanFilename,
                localURL: stagedURL
            )
            let result = try await backend.uploadStagedFiles(
                [input],
                destinationHint: destinationHint,
                format: format,
                customTemplate: customTemplate,
                copyToClipboard: copyToClipboard
            )
            response = try makeUploadBatchResponse(result)
        } catch let error as AutomationError {
            response = .error(error)
        } catch {
            response = .error(AutomationError(.uploadFailed, error.localizedDescription))
        }

        let elapsed = start.duration(to: .now)
        let ms = max(0, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
        store.appendAuditEntry(
            AutomationAuditEntry(
                source: source,
                tool: "upload_file_stream",
                summary: cleanFilename,
                succeeded: !response.isError,
                errorCode: response.errorCode?.rawValue,
                durationMs: ms
            )
        )
        onAuditUpdated?()
        return response
    }

    // MARK: - Tool Dispatch

    private func dispatch(tool: String, arguments: [String: JSONValue]) async throws -> AutomationToolResponse {
        let permissions = store.configuration().permissions

        switch tool {
        case "get_status":
            let snapshot = try await backend.statusSnapshot()
            let status = AutomationStatusSummary(
                appVersion: snapshot.appVersion,
                protocolVersion: Self.mcpProtocolVersion,
                canUpload: snapshot.canUpload,
                isPro: snapshot.isPro,
                remainingTrialDays: snapshot.remainingTrialDays,
                entitlementStatus: snapshot.entitlementStatus,
                defaultDestinationID: snapshot.defaultDestinationID,
                defaultDestinationName: snapshot.defaultDestinationName,
                defaultLinkFormat: snapshot.defaultLinkFormat,
                encodeURLPath: snapshot.encodeURLPath,
                destinationCount: snapshot.destinationCount,
                historyCount: snapshot.historyCount,
                authorizedFolderCount: store.authorizedFolders().count,
                permissions: permissions
            )
            let summary = "uPic \(status.appVersion) · \(status.entitlementStatus) · default=\(status.defaultDestinationName ?? "none") · destinations=\(status.destinationCount) · history=\(status.historyCount)"
            return AutomationToolResponse(
                isError: false,
                summaryText: summary,
                structured: try JSONValue.fromEncodable(status)
            )

        case "list_destinations":
            let destinations = try await backend.listDestinations()
            let lines = destinations.map { item in
                let marker = item.isDefault ? " [default]" : ""
                let ready = item.isReady ? "ready" : "needs-setup"
                return "- \(item.name) (\(item.serviceName), id=\(item.id), \(ready))\(marker)"
            }
            let text = destinations.isEmpty
                ? "No destinations configured in uPic yet."
                : lines.joined(separator: "\n")
            return AutomationToolResponse(
                isError: false,
                summaryText: text,
                structured: .object([
                    "count": .int(Int64(destinations.count)),
                    "destinations": try JSONValue.fromEncodable(destinations)
                ])
            )

        case "search_history":
            let query = arguments["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let destinationHint = arguments["destination"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileTypeRaw = arguments["file_type"]?.stringValue ?? "all"
            guard let fileType = AutomationHistoryFileType(rawValue: fileTypeRaw) else {
                throw AutomationError(.invalidArgument, L10n.tr("不支持的文件类型筛选：\(fileTypeRaw)"))
            }
            let orderRaw = arguments["order"]?.stringValue ?? "newest"
            guard let order = AutomationHistoryOrder(rawValue: orderRaw) else {
                throw AutomationError(.invalidArgument, L10n.tr("不支持的排序方式：\(orderRaw)"))
            }
            let limit = min(max(arguments["limit"]?.intValue ?? 20, 1), 100)
            let offset = max(arguments["offset"]?.intValue ?? 0, 0)
            let result = try await backend.searchHistory(
                query: query?.isEmpty == true ? nil : query,
                destinationHint: destinationHint?.isEmpty == true ? nil : destinationHint,
                fileType: fileType,
                order: order,
                limit: limit,
                offset: offset
            )
            let lines = result.records.map { record in
                "- [\(record.id)] \(record.filename) (\(record.destinationName)) -> \(record.formattedLink)"
            }
            let text = result.records.isEmpty
                ? "No matching upload records found."
                : "Showing \(result.records.count) of \(result.total) records:\n" + lines.joined(separator: "\n")
            return AutomationToolResponse(
                isError: false,
                summaryText: text,
                structured: try JSONValue.fromEncodable(result)
            )

        case "format_links":
            let format = try parseLinkFormat(arguments["link_format"]?.stringValue)
            let customTemplate = arguments["custom_template"]?.stringValue
            let destinationHint = arguments["destination"]?.stringValue
            let urls = (arguments["urls"]?.arrayValue ?? []).compactMap(\.stringValue)
            let filenames = (arguments["filenames"]?.arrayValue ?? []).compactMap(\.stringValue)
            let recordIDStrings = (arguments["record_ids"]?.arrayValue ?? []).compactMap(\.stringValue)
            var recordIDs: [UUID] = []
            for raw in recordIDStrings {
                guard let id = UUID(uuidString: raw) else {
                    throw AutomationError(.invalidArgument, L10n.tr("无效的历史记录 ID：\(raw)"))
                }
                recordIDs.append(id)
            }
            guard !urls.isEmpty || !recordIDs.isEmpty else {
                throw AutomationError(.invalidArgument, L10n.tr("请提供 urls 或 record_ids 参数。"))
            }
            let formatted = try await backend.formatLinks(
                urls: urls,
                filenames: filenames,
                recordIDs: recordIDs,
                format: format,
                customTemplate: customTemplate,
                destinationHint: destinationHint
            )
            return AutomationToolResponse(
                isError: false,
                summaryText: formatted.combined,
                structured: try JSONValue.fromEncodable(formatted)
            )

        case "upload_files":
            return try await handleUploadFiles(arguments: arguments)

        case "upload_content":
            return try await handleUploadContent(arguments: arguments)

        case "upload_remote_url":
            return try await handleUploadRemoteURL(arguments: arguments)

        case "upload_clipboard":
            guard permissions.allowClipboardUpload else {
                throw AutomationError(
                    .permissionDenied,
                    L10n.tr("未开启“允许上传剪贴板内容”权限。请在 uPic 的“设置 → 集成 → AI 与 CLI”中开启。")
                )
            }
            let destinationHint = arguments["destination"]?.stringValue
            let format = try parseLinkFormat(arguments["link_format"]?.stringValue)
            let customTemplate = arguments["custom_template"]?.stringValue
            let copyToClipboard = arguments["copy_to_clipboard"]?.boolValue ?? false
            let result = try await backend.uploadClipboard(
                destinationHint: destinationHint,
                format: format,
                customTemplate: customTemplate,
                copyToClipboard: copyToClipboard
            )
            return try makeUploadBatchResponse(result)

        case "set_default_destination":
            guard permissions.allowConfigurationMutation else {
                throw AutomationError(
                    .permissionDenied,
                    L10n.tr("未开启“允许修改默认上传目标与链接格式”权限。请在 uPic 的“设置 → 集成 → AI 与 CLI”中开启。")
                )
            }
            let destinationHint = arguments["destination"]?.stringValue
            let formatArg = arguments["default_link_format"]?.stringValue
            let formatOption = try formatArg.map { try parseLinkFormat($0) }
            guard destinationHint != nil || formatOption != nil else {
                throw AutomationError(.invalidArgument, L10n.tr("请至少提供 destination 或 default_link_format 之一。"))
            }
            let result = try await backend.setDefaultDestination(
                destinationHint: destinationHint,
                defaultLinkFormat: formatOption
            )
            let summary = "Updated defaults: destination=\(result.defaultDestinationName ?? "unchanged"), link_format=\(result.defaultLinkFormat)"
            return AutomationToolResponse(
                isError: false,
                summaryText: summary,
                structured: try JSONValue.fromEncodable(result)
            )

        case "reupload_record":
            guard let rawID = arguments["record_id"]?.stringValue, let recordID = UUID(uuidString: rawID) else {
                throw AutomationError(.invalidArgument, L10n.tr("请提供有效的历史记录 ID（record_id）。"))
            }
            guard let destinationHint = arguments["destination"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !destinationHint.isEmpty else {
                throw AutomationError(.invalidArgument, L10n.tr("请指定上传目标（destination）。"))
            }
            let format = try parseLinkFormat(arguments["link_format"]?.stringValue)
            let customTemplate = arguments["custom_template"]?.stringValue
            let copyToClipboard = arguments["copy_to_clipboard"]?.boolValue ?? false
            let item = try await backend.reuploadRecord(
                recordID: recordID,
                destinationHint: destinationHint,
                format: format,
                customTemplate: customTemplate,
                copyToClipboard: copyToClipboard
            )
            let text = item.succeeded
                ? "\(item.filename) -> \(item.formattedLink ?? item.url ?? "")"
                : "\(item.filename) failed: \(item.errorMessage ?? "unknown error")"
            return AutomationToolResponse(
                isError: !item.succeeded,
                errorCode: item.succeeded ? nil : .uploadFailed,
                summaryText: text,
                structured: try JSONValue.fromEncodable(item)
            )

        case "delete_history_record":
            guard permissions.allowHistoryDeletion else {
                throw AutomationError(
                    .permissionDenied,
                    L10n.tr("未开启“允许删除本地上传历史”权限。请在 uPic 的“设置 → 集成 → AI 与 CLI”中开启。")
                )
            }
            guard let rawID = arguments["record_id"]?.stringValue, let recordID = UUID(uuidString: rawID) else {
                throw AutomationError(.invalidArgument, L10n.tr("请提供有效的历史记录 ID（record_id）。"))
            }
            let alsoDeleteRemote = arguments["also_delete_remote"]?.boolValue ?? false
            if alsoDeleteRemote && !permissions.allowRemoteDeletion {
                throw AutomationError(
                    .permissionDenied,
                    L10n.tr("未开启“允许同时删除远端文件”权限。请在 uPic 的“设置 → 集成 → AI 与 CLI”中单独开启。")
                )
            }
            let result = try await backend.deleteHistoryRecord(
                recordID: recordID,
                alsoDeleteRemote: alsoDeleteRemote,
                requireUserConfirmation: alsoDeleteRemote && permissions.confirmRemoteDeletion
            )
            let text = result.deletedRemoteObject
                ? "Deleted local history record \(result.recordID) and its remote object."
                : "Deleted local history record \(result.recordID) (remote object preserved)."
            return AutomationToolResponse(
                isError: false,
                summaryText: text,
                structured: try JSONValue.fromEncodable(result)
            )

        default:
            throw AutomationError(.notFound, L10n.tr("未知工具：\(tool)"))
        }
    }

    // MARK: - Upload Handlers

    private func handleUploadFiles(arguments: [String: JSONValue]) async throws -> AutomationToolResponse {
        let rawPaths: [String]
        if let pathsArray = arguments["paths"]?.arrayValue {
            rawPaths = pathsArray.compactMap(\.stringValue)
        } else if let filesArray = arguments["files"]?.arrayValue {
            rawPaths = filesArray.compactMap { entry in
                if let str = entry.stringValue { return str }
                return entry.objectValue?["path"]?.stringValue
            }
        } else if let single = arguments["path"]?.stringValue {
            rawPaths = [single]
        } else {
            rawPaths = []
        }

        guard !rawPaths.isEmpty else {
            throw AutomationError(.invalidArgument, L10n.tr("请提供至少一个本地文件路径（paths）。"))
        }

        let destinationHint = arguments["destination"]?.stringValue
        let format = try parseLinkFormat(arguments["link_format"]?.stringValue)
        let customTemplate = arguments["custom_template"]?.stringValue
        let copyToClipboard = arguments["copy_to_clipboard"]?.boolValue ?? false

        let folders = store.authorizedFolders()
        var leases: [AuthorizedFileLease] = []
        defer { leases.forEach { $0.release() } }

        // Resolve each path independently so one unauthorized/missing file never
        // prevents uploading valid files in the same batch!
        struct ResolvedEntry {
            let inputPath: String
            let lease: AuthorizedFileLease?
            let preflightError: AutomationError?
        }

        var entries: [ResolvedEntry] = []
        for path in rawPaths {
            do {
                let lease = try folderAccess.acquireReadLease(for: path, folders: folders)
                leases.append(lease)
                entries.append(ResolvedEntry(inputPath: path, lease: lease, preflightError: nil))
            } catch let error as AutomationError {
                entries.append(ResolvedEntry(inputPath: path, lease: nil, preflightError: error))
            } catch {
                entries.append(ResolvedEntry(inputPath: path, lease: nil, preflightError: AutomationError(.invalidArgument, error.localizedDescription)))
            }
        }

        let validInputs = entries.compactMap { entry -> AutomationStagedInput? in
            guard let lease = entry.lease else { return nil }
            return AutomationStagedInput(
                displayPath: entry.inputPath,
                filename: lease.filename,
                localURL: lease.fileURL
            )
        }

        if validInputs.isEmpty {
            let firstError = entries.compactMap(\.preflightError).first
                ?? AutomationError(.invalidArgument, L10n.tr("没有可上传的有效文件。"))
            if entries.count == 1 {
                throw firstError
            }
            let failedItems = entries.map { entry in
                AutomationUploadItemResult(
                    input: entry.inputPath,
                    filename: URL(fileURLWithPath: entry.inputPath).lastPathComponent,
                    status: "failed",
                    errorCode: entry.preflightError?.code.rawValue ?? AutomationErrorCode.invalidArgument.rawValue,
                    errorMessage: entry.preflightError?.message ?? L10n.tr("文件无法上传。")
                )
            }
            let batch = AutomationUploadBatchResult(
                destinationID: "",
                destinationName: destinationHint ?? "",
                linkFormat: format.rawValue,
                copiedToClipboard: false,
                items: failedItems
            )
            return try makeUploadBatchResponse(batch)
        }

        let uploadedBatch = try await backend.uploadStagedFiles(
            validInputs,
            destinationHint: destinationHint,
            format: format,
            customTemplate: customTemplate,
            copyToClipboard: copyToClipboard
        )

        // Merge preflight failures back in exact original input order.
        var uploadedIterator = uploadedBatch.items.makeIterator()
        var mergedItems: [AutomationUploadItemResult] = []
        mergedItems.reserveCapacity(entries.count)
        for entry in entries {
            if entry.lease != nil, let item = uploadedIterator.next() {
                mergedItems.append(item)
            } else {
                let err = entry.preflightError ?? AutomationError(.invalidArgument, L10n.tr("文件无法上传。"))
                mergedItems.append(
                    AutomationUploadItemResult(
                        input: entry.inputPath,
                        filename: URL(fileURLWithPath: entry.inputPath).lastPathComponent,
                        status: "failed",
                        destinationID: uploadedBatch.destinationID,
                        destinationName: uploadedBatch.destinationName,
                        errorCode: err.code.rawValue,
                        errorMessage: err.message
                    )
                )
            }
        }

        let finalBatch = AutomationUploadBatchResult(
            destinationID: uploadedBatch.destinationID,
            destinationName: uploadedBatch.destinationName,
            linkFormat: uploadedBatch.linkFormat,
            copiedToClipboard: uploadedBatch.copiedToClipboard,
            items: mergedItems
        )
        return try makeUploadBatchResponse(finalBatch)
    }

    private func handleUploadContent(arguments: [String: JSONValue]) async throws -> AutomationToolResponse {
        guard let rawFilename = arguments["filename"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawFilename.isEmpty else {
            throw AutomationError(.invalidArgument, L10n.tr("请提供文件名（filename），例如 diagram.svg 或 chart.png。"))
        }
        let filename = sanitizeFilename(rawFilename)
        if let reason = SensitivePathGuard.blockedReason(for: filename) {
            throw AutomationError(.sensitivePathBlocked, reason)
        }

        let payloadData: Data
        if let base64 = arguments["content_base64"]?.stringValue {
            guard let decoded = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !decoded.isEmpty else {
                throw AutomationError(.invalidArgument, L10n.tr("content_base64 不是有效的 Base64 数据。"))
            }
            payloadData = decoded
        } else if let text = arguments["content_text"]?.stringValue {
            guard !text.isEmpty else {
                throw AutomationError(.invalidArgument, L10n.tr("content_text 不能为空。"))
            }
            payloadData = Data(text.utf8)
        } else {
            throw AutomationError(.invalidArgument, L10n.tr("请提供 content_base64 或 content_text 参数。"))
        }

        guard payloadData.count <= Self.maxInlineContentBytes else {
            throw AutomationError(.payloadTooLarge, L10n.tr("单次内联内容上传不能超过 20 MB，大文件请使用 upload_files 或 upic CLI。"))
        }

        let destinationHint = arguments["destination"]?.stringValue
        let format = try parseLinkFormat(arguments["link_format"]?.stringValue)
        let customTemplate = arguments["custom_template"]?.stringValue
        let copyToClipboard = arguments["copy_to_clipboard"]?.boolValue ?? false

        let stagedURL = try await TemporaryUploadFiles.write(payloadData, filename: filename)
        defer { TemporaryUploadFiles.cleanUp([stagedURL]) }

        let result = try await backend.uploadStagedFiles(
            [AutomationStagedInput(displayPath: filename, filename: filename, localURL: stagedURL)],
            destinationHint: destinationHint,
            format: format,
            customTemplate: customTemplate,
            copyToClipboard: copyToClipboard
        )
        return try makeUploadBatchResponse(result)
    }

    private func handleUploadRemoteURL(arguments: [String: JSONValue]) async throws -> AutomationToolResponse {
        var rawURLs: [String] = []
        if let list = arguments["urls"]?.arrayValue {
            rawURLs = list.compactMap(\.stringValue)
        } else if let single = arguments["url"]?.stringValue {
            rawURLs = [single]
        }
        guard !rawURLs.isEmpty else {
            throw AutomationError(.invalidArgument, L10n.tr("请提供至少一个 HTTP 或 HTTPS 链接（url 或 urls）。"))
        }

        var parsedURLs: [URL] = []
        for raw in rawURLs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  url.host?.isEmpty == false else {
                throw AutomationError(.invalidArgument, L10n.tr("无效的网络链接：\(raw)"))
            }
            parsedURLs.append(url)
        }

        let destinationHint = arguments["destination"]?.stringValue
        let format = try parseLinkFormat(arguments["link_format"]?.stringValue)
        let customTemplate = arguments["custom_template"]?.stringValue
        let copyToClipboard = arguments["copy_to_clipboard"]?.boolValue ?? false

        let result = try await backend.uploadRemoteURLs(
            parsedURLs,
            destinationHint: destinationHint,
            format: format,
            customTemplate: customTemplate,
            copyToClipboard: copyToClipboard
        )
        return try makeUploadBatchResponse(result)
    }

    // MARK: - Formatting Helpers

    private func parseLinkFormat(_ raw: String?) throws -> AutomationLinkFormatOption {
        guard let raw, !raw.isEmpty else { return .appDefault }
        guard let parsed = AutomationLinkFormatOption(rawValue: raw.lowercased()) else {
            throw AutomationError(.invalidArgument, L10n.tr("不支持的链接格式：\(raw)。可选值：app_default、url、markdown、html、custom。"))
        }
        return parsed
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty || base == "." || base == ".." ? "upload.bin" : base
    }

    private func makeUploadBatchResponse(_ batch: AutomationUploadBatchResult) throws -> AutomationToolResponse {
        let lines = batch.items.map { item -> String in
            if item.succeeded {
                return "\(item.filename): \(item.formattedLink ?? item.url ?? "")"
            }
            return "\(item.filename): FAILED (\(item.errorCode ?? "ERROR")) \(item.errorMessage ?? "")"
        }
        let allFailed = batch.succeededCount == 0 && batch.failedCount > 0
        let firstErrorCode = batch.items.first(where: { !$0.succeeded })?.errorCode.flatMap(AutomationErrorCode.init(rawValue:))
        return AutomationToolResponse(
            isError: allFailed,
            errorCode: allFailed ? (firstErrorCode ?? .uploadFailed) : nil,
            summaryText: lines.joined(separator: "\n"),
            structured: try JSONValue.fromEncodable(batch)
        )
    }

    private func summarizeInvocation(tool: String, arguments: [String: JSONValue]) -> String {
        switch tool {
        case "upload_files":
            let count = arguments["paths"]?.arrayValue?.count
                ?? arguments["files"]?.arrayValue?.count
                ?? (arguments["path"]?.stringValue != nil ? 1 : 0)
            return count == 1 ? "1 file" : "\(count) files"
        case "upload_content":
            return arguments["filename"]?.stringValue ?? "inline"
        case "upload_remote_url":
            let count = arguments["urls"]?.arrayValue?.count ?? (arguments["url"]?.stringValue != nil ? 1 : 0)
            return count == 1 ? "1 URL" : "\(count) URLs"
        case "search_history":
            return arguments["query"]?.stringValue ?? "recent"
        case "delete_history_record":
            let remote = arguments["also_delete_remote"]?.boolValue == true ? "+remote" : "local"
            return "\(arguments["record_id"]?.stringValue ?? "") (\(remote))"
        case "reupload_record":
            return "-> \(arguments["destination"]?.stringValue ?? "")"
        case "set_default_destination":
            return arguments["destination"]?.stringValue ?? arguments["default_link_format"]?.stringValue ?? ""
        default:
            return tool
        }
    }
}
