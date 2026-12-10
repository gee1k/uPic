import Foundation

/// Implements MCP JSON-RPC 2.0 protocol handling (`2025-11-25`, compatible with
/// `2025-06-18` and `2025-03-26`) over Streamable HTTP or bridged stdio.
public struct MCPHandler: Sendable {
    public static let supportedProtocolVersions = [
        "2025-11-25",
        "2025-06-18",
        "2025-03-26"
    ]

    public let engine: AutomationEngine
    public let serverVersion: String

    public init(engine: AutomationEngine, serverVersion: String = "2.1.0") {
        self.engine = engine
        self.serverVersion = serverVersion
    }

    public struct Outcome: Sendable, Equatable {
        public let responseBody: JSONValue?
        public let isInitialize: Bool

        public init(responseBody: JSONValue?, isInitialize: Bool = false) {
            self.responseBody = responseBody
            self.isInitialize = isInitialize
        }
    }

    public func handleMessage(_ message: JSONValue, source: String = "mcp") async -> Outcome {
        if case let .array(batch) = message {
            guard !batch.isEmpty else {
                return Outcome(responseBody: jsonRPCError(id: .null, code: -32600, message: "Invalid empty JSON-RPC batch"))
            }
            var responses: [JSONValue] = []
            var initialized = false
            for item in batch {
                let outcome = await handleSingle(item, source: source)
                if outcome.isInitialize { initialized = true }
                if let body = outcome.responseBody {
                    responses.append(body)
                }
            }
            return Outcome(
                responseBody: responses.isEmpty ? nil : .array(responses),
                isInitialize: initialized
            )
        }
        return await handleSingle(message, source: source)
    }

    private func handleSingle(_ message: JSONValue, source: String) async -> Outcome {
        guard let object = message.objectValue,
              object["jsonrpc"]?.stringValue == "2.0",
              let method = object["method"]?.stringValue else {
            let id = message.objectValue?["id"] ?? .null
            return Outcome(responseBody: jsonRPCError(id: id, code: -32600, message: "Invalid JSON-RPC 2.0 request"))
        }

        let id = object["id"]
        let isNotification = id == nil
        let params = object["params"]?.objectValue ?? [:]

        if method.hasPrefix("notifications/") {
            return Outcome(responseBody: nil)
        }

        switch method {
        case "initialize":
            let requestedVersion = params["protocolVersion"]?.stringValue
            let negotiated = requestedVersion.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
                ?? AutomationEngine.mcpProtocolVersion
            let result: JSONValue = [
                "protocolVersion": .string(negotiated),
                "capabilities": [
                    "tools": ["listChanged": false],
                    "resources": ["subscribe": false, "listChanged": false],
                    "prompts": ["listChanged": false]
                ],
                "serverInfo": [
                    "name": "uPic",
                    "title": "uPic Native Upload & Media Gateway",
                    "version": .string(serverVersion)
                ],
                "instructions": "Use uPic tools to upload local files, inline generated assets (SVG/PNG/text), or remote URLs to the user's configured cloud storage destinations, search upload history to reuse existing links, and format links. Storage credentials stay inside uPic and are never exposed."
            ]
            return Outcome(
                responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: result),
                isInitialize: true
            )

        case "ping":
            return Outcome(responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: [:]))

        case "tools/list":
            let result: JSONValue = ["tools": .array(Self.toolDefinitions())]
            return Outcome(responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: result))

        case "tools/call":
            guard let name = params["name"]?.stringValue, !name.isEmpty else {
                return Outcome(responseBody: isNotification ? nil : jsonRPCError(id: id!, code: -32602, message: "Missing tool name"))
            }
            let arguments = params["arguments"]?.objectValue ?? [:]
            let toolResponse = await engine.invoke(tool: name, arguments: arguments, source: source)
            let result: JSONValue = [
                "content": [
                    [
                        "type": "text",
                        "text": .string(toolResponse.summaryText)
                    ]
                ],
                "structuredContent": toolResponse.structured,
                "isError": .bool(toolResponse.isError)
            ]
            return Outcome(responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: result))

        case "resources/list":
            let resources: JSONValue = [
                "resources": [
                    [
                        "uri": "upic://status",
                        "name": "uPic Status",
                        "description": "Current uPic version, default destination, link format, trial/Pro status, and active AI permissions.",
                        "mimeType": "application/json"
                    ],
                    [
                        "uri": "upic://destinations",
                        "name": "Upload Destinations",
                        "description": "Configured cloud storage destinations in uPic (public metadata only, never credentials).",
                        "mimeType": "application/json"
                    ],
                    [
                        "uri": "upic://history/recent",
                        "name": "Recent Upload History",
                        "description": "Most recent 20 upload records synced across the user's devices.",
                        "mimeType": "application/json"
                    ]
                ]
            ]
            return Outcome(responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: resources))

        case "resources/read":
            guard let uri = params["uri"]?.stringValue else {
                return Outcome(responseBody: isNotification ? nil : jsonRPCError(id: id!, code: -32602, message: "Missing resource uri"))
            }
            let toolResponse: AutomationToolResponse
            switch uri {
            case "upic://status":
                toolResponse = await engine.invoke(tool: "get_status", arguments: [:], source: source)
            case "upic://destinations":
                toolResponse = await engine.invoke(tool: "list_destinations", arguments: [:], source: source)
            case "upic://history/recent":
                toolResponse = await engine.invoke(tool: "search_history", arguments: ["limit": 20], source: source)
            default:
                return Outcome(responseBody: isNotification ? nil : jsonRPCError(id: id!, code: -32002, message: "Unknown resource URI: \(uri)"))
            }
            let payloadText = (try? String(decoding: toolResponse.structured.encodedData(prettyPrinted: true), as: UTF8.self)) ?? toolResponse.summaryText
            let result: JSONValue = [
                "contents": [
                    [
                        "uri": .string(uri),
                        "mimeType": "application/json",
                        "text": .string(payloadText)
                    ]
                ]
            ]
            return Outcome(responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: result))

        case "prompts/list":
            let prompts: JSONValue = [
                "prompts": [
                    [
                        "name": "upload-markdown-images",
                        "description": "Upload local images referenced in a Markdown document via uPic and replace relative paths with hosted links while preserving alt text.",
                        "arguments": [
                            [
                                "name": "document_path",
                                "description": "Path to the Markdown document to process.",
                                "required": true
                            ],
                            [
                                "name": "destination",
                                "description": "Optional uPic destination name or ID.",
                                "required": false
                            ]
                        ]
                    ],
                    [
                        "name": "migrate-remote-images",
                        "description": "Re-host external image URLs found in a Markdown or HTML document into the user's own storage destination via uPic.",
                        "arguments": [
                            [
                                "name": "document_path",
                                "description": "Path to the document containing external image URLs.",
                                "required": true
                            ],
                            [
                                "name": "destination",
                                "description": "Optional target uPic destination name or ID.",
                                "required": false
                            ]
                        ]
                    ]
                ]
            ]
            return Outcome(responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: prompts))

        case "prompts/get":
            guard let name = params["name"]?.stringValue else {
                return Outcome(responseBody: isNotification ? nil : jsonRPCError(id: id!, code: -32602, message: "Missing prompt name"))
            }
            let args = params["arguments"]?.objectValue ?? [:]
            let docPath = args["document_path"]?.stringValue ?? "<document_path>"
            let dest = args["destination"]?.stringValue
            let destClause = dest.map { " to uPic destination \"\($0)\"" } ?? " to the default uPic destination"
            let promptText: String
            switch name {
            case "upload-markdown-images":
                promptText = """
                Read the Markdown document at \(docPath). Find all local image references, check whether any matching filename was recently uploaded via uPic (`search_history`) when appropriate, upload the local image files\(destClause) using `upload_files` with `link_format: "url"`, and replace only the image URLs in the Markdown while preserving each image's original alt text and title. If any single file fails, keep the succeeded replacements and report which file failed.
                """
            case "migrate-remote-images":
                promptText = """
                Read the document at \(docPath). Extract external http/https image URLs that should be re-hosted, call uPic `upload_remote_url`\(destClause) with `link_format: "url"`, and update the document with the newly hosted URLs while preserving all alt text and surrounding formatting. Report any failed URLs clearly.
                """
            default:
                return Outcome(responseBody: isNotification ? nil : jsonRPCError(id: id!, code: -32602, message: "Unknown prompt: \(name)"))
            }
            let result: JSONValue = [
                "description": .string(name),
                "messages": [
                    [
                        "role": "user",
                        "content": [
                            "type": "text",
                            "text": .string(promptText)
                        ]
                    ]
                ]
            ]
            return Outcome(responseBody: isNotification ? nil : jsonRPCResult(id: id!, result: result))

        default:
            return Outcome(responseBody: isNotification ? nil : jsonRPCError(id: id!, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func jsonRPCResult(id: JSONValue, result: JSONValue) -> JSONValue {
        [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
    }

    private func jsonRPCError(id: JSONValue, code: Int64, message: String) -> JSONValue {
        [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": .int(code),
                "message": .string(message)
            ]
        ]
    }

    // MARK: - Tool Schemas

    public static func toolDefinitions() -> [JSONValue] {
        let linkFormatSchema: JSONValue = [
            "type": "string",
            "enum": ["app_default", "url", "markdown", "html", "custom"],
            "description": "Link output format. Defaults to app_default (uses uPic's current Link Format setting)."
        ]

        return [
            tool(
                name: "get_status",
                title: "Get uPic Status",
                description: "Return uPic app version, default destination, default link format, Pro/trial upload availability, destination/history counts, and active AI permission settings.",
                properties: [:],
                required: [],
                readOnly: true, destructive: false, idempotent: true, openWorld: false
            ),
            tool(
                name: "list_destinations",
                title: "List Upload Destinations",
                description: "List all cloud storage destinations configured in uPic (public metadata such as ID, name, service, readiness, and capabilities; never credentials).",
                properties: [:],
                required: [],
                readOnly: true, destructive: false, idempotent: true, openWorld: false
            ),
            tool(
                name: "search_history",
                title: "Search Upload History",
                description: "Search and filter uPic's upload history (synced across Mac/iPhone/iPad) by filename, destination, or file type to reuse existing uploaded URLs.",
                properties: [
                    "query": ["type": "string", "description": "Substring to match against filename or destination name."],
                    "destination": ["type": "string", "description": "Filter by destination UUID or exact name."],
                    "file_type": ["type": "string", "enum": ["all", "images", "videos", "files"], "description": "Filter by media category."],
                    "order": ["type": "string", "enum": ["newest", "oldest", "filename"], "description": "Sort order (default: newest)."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "Max records to return (default: 20)."],
                    "offset": ["type": "integer", "minimum": 0, "description": "Pagination offset (default: 0)."]
                ],
                required: [],
                readOnly: true, destructive: false, idempotent: true, openWorld: false
            ),
            tool(
                name: "format_links",
                title: "Format Upload Links",
                description: "Format raw URLs or existing history record IDs using uPic's Link Format rules (URL, Markdown, HTML, custom template, URL path encoding, and destination CDN suffix).",
                properties: [
                    "urls": ["type": "array", "items": ["type": "string"], "description": "Raw http/https URLs to format."],
                    "filenames": ["type": "array", "items": ["type": "string"], "description": "Optional display filenames aligned with urls."],
                    "record_ids": ["type": "array", "items": ["type": "string"], "description": "Existing uPic upload record UUIDs to format."],
                    "link_format": linkFormatSchema,
                    "custom_template": ["type": "string", "description": "Optional custom template using {url} and {filename} when link_format is custom."],
                    "destination": ["type": "string", "description": "Optional destination ID or name whose CDN URL suffix should be applied to raw urls."]
                ],
                required: [],
                readOnly: true, destructive: false, idempotent: true, openWorld: false
            ),
            tool(
                name: "upload_files",
                title: "Upload Local Files",
                description: "Upload one or more local files to uPic. Returns per-file structured results in input order so partial failures never lose successful links. Files must be inside a folder authorized in uPic Settings (or uploaded through the upic CLI / stdio bridge).",
                properties: [
                    "paths": ["type": "array", "items": ["type": "string"], "description": "Absolute local file paths to upload."],
                    "destination": ["type": "string", "description": "Optional destination UUID or name. Uses default destination when omitted."],
                    "link_format": linkFormatSchema,
                    "custom_template": ["type": "string", "description": "Optional custom template when link_format is custom."],
                    "copy_to_clipboard": ["type": "boolean", "description": "Copy formatted links to the macOS clipboard after upload (default: false)."]
                ],
                required: ["paths"],
                readOnly: false, destructive: false, idempotent: false, openWorld: true
            ),
            tool(
                name: "upload_content",
                title: "Upload Inline Content",
                description: "Upload generated or in-memory content (base64 binary such as PNG/WebP/PDF, or plain UTF-8 text such as SVG/Mermaid/JSON) directly to uPic without needing an authorized local folder. Maximum 20 MiB per call.",
                properties: [
                    "filename": ["type": "string", "description": "Filename with extension (e.g., architecture.svg or chart.png)."],
                    "content_base64": ["type": "string", "description": "Base64-encoded file bytes (provide either content_base64 or content_text)."],
                    "content_text": ["type": "string", "description": "UTF-8 text content such as SVG markup (provide either content_base64 or content_text)."],
                    "destination": ["type": "string", "description": "Optional destination UUID or name."],
                    "link_format": linkFormatSchema,
                    "custom_template": ["type": "string", "description": "Optional custom template when link_format is custom."],
                    "copy_to_clipboard": ["type": "boolean", "description": "Copy formatted link to clipboard (default: false)."]
                ],
                required: ["filename"],
                readOnly: false, destructive: false, idempotent: false, openWorld: true
            ),
            tool(
                name: "upload_remote_url",
                title: "Re-host Remote URLs",
                description: "Download one or more public http/https images or files and re-host them to a uPic destination. Returns per-URL structured results.",
                properties: [
                    "url": ["type": "string", "description": "Single public http/https URL to re-host."],
                    "urls": ["type": "array", "items": ["type": "string"], "description": "Multiple public http/https URLs to re-host."],
                    "destination": ["type": "string", "description": "Optional destination UUID or name."],
                    "link_format": linkFormatSchema,
                    "custom_template": ["type": "string", "description": "Optional custom template when link_format is custom."],
                    "copy_to_clipboard": ["type": "boolean", "description": "Copy formatted links to clipboard (default: false)."]
                ],
                required: [],
                readOnly: false, destructive: false, idempotent: false, openWorld: true
            ),
            tool(
                name: "upload_clipboard",
                title: "Upload Clipboard Content",
                description: "Upload the current macOS clipboard image, file, URL, or text through uPic. Requires the user to enable Clipboard Upload permission in uPic Settings.",
                properties: [
                    "destination": ["type": "string", "description": "Optional destination UUID or name."],
                    "link_format": linkFormatSchema,
                    "custom_template": ["type": "string", "description": "Optional custom template when link_format is custom."],
                    "copy_to_clipboard": ["type": "boolean", "description": "Copy the resulting link back to clipboard (default: false)."]
                ],
                required: [],
                readOnly: false, destructive: false, idempotent: false, openWorld: true
            ),
            tool(
                name: "set_default_destination",
                title: "Set Default Destination or Link Format",
                description: "Update uPic's default upload destination and/or default Link Format. Requires Configuration Mutation permission in uPic Settings.",
                properties: [
                    "destination": ["type": "string", "description": "Destination UUID or name to set as default."],
                    "default_link_format": ["type": "string", "enum": ["url", "markdown", "html", "custom"], "description": "Optional new default Link Format."]
                ],
                required: [],
                readOnly: false, destructive: false, idempotent: true, openWorld: false
            ),
            tool(
                name: "reupload_record",
                title: "Re-upload History Record to Another Destination",
                description: "Migrate an existing upload history record to a different uPic destination by downloading its hosted URL and uploading to the new destination.",
                properties: [
                    "record_id": ["type": "string", "description": "UUID of the existing history record."],
                    "destination": ["type": "string", "description": "Target destination UUID or name."],
                    "link_format": linkFormatSchema,
                    "custom_template": ["type": "string", "description": "Optional custom template when link_format is custom."],
                    "copy_to_clipboard": ["type": "boolean", "description": "Copy formatted link to clipboard (default: false)."]
                ],
                required: ["record_id", "destination"],
                readOnly: false, destructive: false, idempotent: false, openWorld: true
            ),
            tool(
                name: "delete_history_record",
                title: "Delete Upload History Record",
                description: "Delete a local uPic history record and optionally delete its remote object from the storage provider. Requires explicit deletion permissions in uPic Settings.",
                properties: [
                    "record_id": ["type": "string", "description": "UUID of the upload history record to delete."],
                    "also_delete_remote": ["type": "boolean", "description": "Also delete the remote file from cloud storage when supported (default: false). Requires Remote Deletion permission."]
                ],
                required: ["record_id"],
                readOnly: false, destructive: true, idempotent: true, openWorld: true
            )
        ]
    }

    private static func tool(
        name: String,
        title: String,
        description: String,
        properties: [String: JSONValue],
        required: [String],
        readOnly: Bool,
        destructive: Bool,
        idempotent: Bool,
        openWorld: Bool
    ) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": "object",
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": .object(schema),
            "annotations": [
                "title": .string(title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "idempotentHint": .bool(idempotent),
                "openWorldHint": .bool(openWorld)
            ]
        ]
    }
}
