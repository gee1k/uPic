import Foundation
import UPicLocalization

public enum AutomationMCPTransport: String, CaseIterable, Identifiable, Sendable {
    case cliStdio
    case streamableHTTP

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cliStdio: "STDIO"
        case .streamableHTTP: L10n.tr("流式 HTTP")
        }
    }

    public var badgeText: String {
        switch self {
        case .cliStdio: "CLI · STDIO"
        case .streamableHTTP: L10n.tr("流式 HTTP")
        }
    }
}

public enum AutomationClientPreset: String, CaseIterable, Identifiable, Sendable {
    case claudeCode
    case codex
    case cursor
    case claudeDesktop
    case vsCode
    case cherryStudio
    case workBuddy
    case generic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "OpenAI Codex"
        case .cursor: "Cursor"
        case .claudeDesktop: "Claude Desktop"
        case .vsCode: "VS Code / Copilot"
        case .cherryStudio: "Cherry Studio"
        case .workBuddy: "WorkBuddy"
        case .generic: L10n.tr("通用 MCP")
        }
    }

    public var supportedTransports: [AutomationMCPTransport] {
        switch self {
        case .claudeDesktop:
            [.cliStdio]
        default:
            [.cliStdio, .streamableHTTP]
        }
    }

    public var supportsHTTP: Bool {
        supportedTransports.contains(.streamableHTTP)
    }

    public var defaultTransport: AutomationMCPTransport {
        .cliStdio
    }

    public func resolvedTransport(_ requested: AutomationMCPTransport) -> AutomationMCPTransport {
        supportedTransports.contains(requested) ? requested : defaultTransport
    }
}

public struct AutomationClientSnippet: Equatable, Sendable {
    public let transport: AutomationMCPTransport
    public let title: String
    public let subtitle: String
    public let code: String
    public let alternateTitle: String?
    public let alternateCode: String?

    public init(
        transport: AutomationMCPTransport,
        title: String,
        subtitle: String,
        code: String,
        alternateTitle: String? = nil,
        alternateCode: String? = nil
    ) {
        self.transport = transport
        self.title = title
        self.subtitle = subtitle
        self.code = code
        self.alternateTitle = alternateTitle
        self.alternateCode = alternateCode
    }
}

/// Generates ready-to-paste client configurations (both CLI `stdio` and
/// `Streamable HTTP`) and the official uPic Agent Skill (`SKILL.md`) for
/// mainstream desktop and CLI AI tools.
public enum ClientConfigGenerator {
    public static func baseURL(port: UInt16) -> String {
        "http://127.0.0.1:\(port)"
    }

    public static func mcpEndpoint(port: UInt16) -> String {
        "\(baseURL(port: port))/mcp"
    }

    public static func loginCommand(port: UInt16, token: String, maskedToken: String? = nil) -> String {
        let displayToken = maskedToken ?? token
        if port == AutomationConfiguration.defaultPort {
            return "upic login --token \(displayToken)"
        }
        return "upic login --port \(port) --token \(displayToken)"
    }

    public static func snippet(
        for client: AutomationClientPreset,
        transport: AutomationMCPTransport? = nil,
        port: UInt16,
        token: String
    ) -> AutomationClientSnippet {
        let effectiveTransport = client.resolvedTransport(transport ?? client.defaultTransport)
        switch effectiveTransport {
        case .cliStdio:
            return cliStdioSnippet(for: client, port: port, token: token)
        case .streamableHTTP:
            return httpSnippet(for: client, port: port, token: token)
        }
    }

    private static func cliStdioSnippet(
        for client: AutomationClientPreset,
        port: UInt16,
        token: String
    ) -> AutomationClientSnippet {
        let endpoint = baseURL(port: port)
        switch client {
        case .claudeCode:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("在终端执行以下命令"),
                subtitle: L10n.tr("按需拉起 uPic，并支持上传任意目录文件。"),
                code: "claude mcp add --transport stdio -e UPIC_MCP_URL=\(endpoint) -e UPIC_MCP_TOKEN=\(token) upic -- upic mcp",
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: "claude mcp add --transport stdio -e UPIC_MCP_URL=\(endpoint) -e UPIC_MCP_TOKEN=\(token) upic -- npx -y @upic/mcp"
            )

        case .codex:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("添加到 ~/.codex/config.toml"),
                subtitle: L10n.tr("支持 Codex CLI 与 Codex 桌面端，保存并重启会话后生效。"),
                code: """
                [mcp_servers.upic]
                command = "upic"
                args = ["mcp"]
                env = { UPIC_MCP_URL = "\(endpoint)", UPIC_MCP_TOKEN = "\(token)" }
                """,
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: """
                [mcp_servers.upic]
                command = "npx"
                args = ["-y", "@upic/mcp"]
                env = { UPIC_MCP_URL = "\(endpoint)", UPIC_MCP_TOKEN = "\(token)" }
                """
            )

        case .cursor:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("添加到 ~/.cursor/mcp.json"),
                subtitle: L10n.tr("在 Cursor Settings → MCP 中保存后生效，可直接上传任意项目目录中的文件。"),
                code: """
                {
                  "mcpServers": {
                    "upic": {
                      "command": "upic",
                      "args": ["mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """,
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: """
                {
                  "mcpServers": {
                    "upic": {
                      "command": "npx",
                      "args": ["-y", "@upic/mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """
            )

        case .claudeDesktop:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("添加到 claude_desktop_config.json"),
                subtitle: L10n.tr("保存后重启 Claude Desktop 生效，支持上传任意目录文件。"),
                code: """
                {
                  "mcpServers": {
                    "upic": {
                      "command": "upic",
                      "args": ["mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """,
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: """
                {
                  "mcpServers": {
                    "upic": {
                      "command": "npx",
                      "args": ["-y", "@upic/mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """
            )

        case .vsCode:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("添加到 .vscode/mcp.json 或用户 MCP 设置"),
                subtitle: L10n.tr("适用于 VS Code 与 GitHub Copilot Agent 模式，可直接上传工作区文件。"),
                code: """
                {
                  "servers": {
                    "upic": {
                      "type": "stdio",
                      "command": "upic",
                      "args": ["mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """,
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: """
                {
                  "servers": {
                    "upic": {
                      "type": "stdio",
                      "command": "npx",
                      "args": ["-y", "@upic/mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """
            )

        case .cherryStudio:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("在 Cherry Studio → 设置 → MCP 服务器中添加"),
                subtitle: L10n.tr("类型选择 STDIO，填入命令、参数与环境变量即可连接本地服务。"),
                code: """
                Type: STDIO
                Command: upic
                Args: mcp
                Env:
                UPIC_MCP_URL=\(endpoint)
                UPIC_MCP_TOKEN=\(token)
                """,
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: """
                Type: STDIO
                Command: npx
                Args: -y @upic/mcp
                Env:
                UPIC_MCP_URL=\(endpoint)
                UPIC_MCP_TOKEN=\(token)
                """
            )

        case .workBuddy:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("在 WorkBuddy MCP 设置中添加"),
                subtitle: L10n.tr("保存后即可连接 uPic 本地服务，支持上传任意目录文件。"),
                code: """
                {
                  "mcpServers": {
                    "upic": {
                      "command": "upic",
                      "args": ["mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """,
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: """
                {
                  "mcpServers": {
                    "upic": {
                      "command": "npx",
                      "args": ["-y", "@upic/mcp"],
                      "env": {
                        "UPIC_MCP_URL": "\(endpoint)",
                        "UPIC_MCP_TOKEN": "\(token)"
                      }
                    }
                  }
                }
                """
            )

        case .generic:
            return AutomationClientSnippet(
                transport: .cliStdio,
                title: L10n.tr("标准 MCP STDIO 启动命令"),
                subtitle: L10n.tr("适用于所有支持 STDIO 的 MCP 客户端，传入本机端口与访问密钥即可连接。"),
                code: """
                Transport: stdio
                Command: upic
                Args: ["mcp"]
                Env: UPIC_MCP_URL=\(endpoint), UPIC_MCP_TOKEN=\(token)
                """,
                alternateTitle: L10n.tr("或免安装运行（需 Node.js）"),
                alternateCode: """
                Transport: stdio
                Command: npx
                Args: ["-y", "@upic/mcp"]
                Env: UPIC_MCP_URL=\(endpoint), UPIC_MCP_TOKEN=\(token)
                """
            )
        }
    }

    private static func httpSnippet(
        for client: AutomationClientPreset,
        port: UInt16,
        token: String
    ) -> AutomationClientSnippet {
        let endpoint = mcpEndpoint(port: port)
        switch client {
        case .claudeCode:
            return AutomationClientSnippet(
                transport: .streamableHTTP,
                title: L10n.tr("在终端执行以下命令"),
                subtitle: L10n.tr("无需安装命令行，直接连接本机流式 HTTP 端点。"),
                code: """
                claude mcp add --transport http upic \(endpoint) \\
                  --header "Authorization: Bearer \(token)"
                """
            )

        case .codex:
            return AutomationClientSnippet(
                transport: .streamableHTTP,
                title: L10n.tr("添加到 ~/.codex/config.toml"),
                subtitle: L10n.tr("无需安装命令行，重启会话后即可使用 uPic 工具。"),
                code: """
                [mcp_servers.upic]
                url = "\(endpoint)"
                http_headers = { "Authorization" = "Bearer \(token)" }
                """
            )

        case .cursor:
            return AutomationClientSnippet(
                transport: .streamableHTTP,
                title: L10n.tr("添加到 ~/.cursor/mcp.json"),
                subtitle: L10n.tr("无需安装命令行，在 Cursor Settings → MCP 中保存后自动生效。"),
                code: """
                {
                  "mcpServers": {
                    "upic": {
                      "url": "\(endpoint)",
                      "headers": {
                        "Authorization": "Bearer \(token)"
                      }
                    }
                  }
                }
                """
            )

        case .claudeDesktop:
            return cliStdioSnippet(for: .claudeDesktop, port: port, token: token)

        case .vsCode:
            return AutomationClientSnippet(
                transport: .streamableHTTP,
                title: L10n.tr("添加到 .vscode/mcp.json 或用户 MCP 设置"),
                subtitle: L10n.tr("无需安装命令行，适用于 VS Code 与 GitHub Copilot Agent 模式。"),
                code: """
                {
                  "servers": {
                    "upic": {
                      "type": "http",
                      "url": "\(endpoint)",
                      "headers": {
                        "Authorization": "Bearer \(token)"
                      }
                    }
                  }
                }
                """
            )

        case .cherryStudio:
            return AutomationClientSnippet(
                transport: .streamableHTTP,
                title: L10n.tr("在 Cherry Studio → 设置 → MCP 服务器中添加"),
                subtitle: L10n.tr("类型选择流式 HTTP（Streamable HTTP），填入地址与认证请求头即可。"),
                code: """
                Type: Streamable HTTP
                URL: \(endpoint)
                Headers:
                Authorization: Bearer \(token)
                """
            )

        case .workBuddy:
            return AutomationClientSnippet(
                transport: .streamableHTTP,
                title: L10n.tr("在 WorkBuddy MCP 设置中添加"),
                subtitle: L10n.tr("无需安装命令行，直接连接 uPic 本地服务。"),
                code: """
                {
                  "mcpServers": {
                    "upic": {
                      "type": "streamableHttp",
                      "url": "\(endpoint)",
                      "headers": {
                        "Authorization": "Bearer \(token)"
                      }
                    }
                  }
                }
                """
            )

        case .generic:
            return AutomationClientSnippet(
                transport: .streamableHTTP,
                title: L10n.tr("标准 MCP 流式 HTTP 端点"),
                subtitle: L10n.tr("仅监听 127.0.0.1，所有请求均须携带访问密钥，并拒绝浏览器跨源请求。"),
                code: """
                Transport: Streamable HTTP
                Endpoint: \(endpoint)
                Method: POST
                Header: Authorization: Bearer \(token)
                """
            )
        }
    }

    /// Generates the official uPic Agent Skill (`SKILL.md`) for Claude Code,
    /// Codex, Cursor, and other Skill-aware coding agents.
    public static func agentSkillMarkdown() -> String {
        """
        ---
        name: upic
        description: Upload local images, generated diagrams/SVG/PNG assets, or remote URLs to the user's configured cloud storage via uPic, search upload history to reuse existing links, and format Markdown/HTML links without touching storage credentials.
        ---

        # uPic Media & File Publishing Skill

        Use uPic whenever the user wants to upload images or files to their own cloud storage (S3 / R2 / OSS / COS / Qiniu / GitHub / WebDAV / Imgur / Lsky / S.EE / Custom HTTP), replace local Markdown image paths with hosted URLs, re-host external images, or find previously uploaded links.

        ## Core Principles

        1. **Never ask for or inspect cloud storage credentials.** All provider keys, compression rules, WebP/AVIF conversion, EXIF stripping, naming rules, and CDN suffixes are handled natively inside uPic.
        2. **Check before re-uploading when appropriate.** When editing an existing article, call `search_history` (or `upic history --query <name> --json`) first if an asset may already have been uploaded.
        3. **Preserve user Markdown semantics.** When replacing local image paths in Markdown, request `link_format: "url"` so you can preserve the author's original `![alt text](...)` and titles verbatim.
        4. **Handle partial batch failures gracefully.** `upload_files` and `upload_remote_url` return per-item results in input order. Always apply succeeded links and report only the failed item(s) for retry.
        5. **Never upload secrets.** Do not attempt to upload `.env`, SSH keys, certificates, or keychains.

        ## Using via MCP (Preferred when connected)

        - Inspect available targets: `list_destinations`
        - Check readiness / Pro status / default destination: `get_status`
        - Upload local files: `upload_files({ paths: [...], destination?: "...", link_format: "url" })`
        - Upload AI-generated SVG/PNG/text without touching disk permissions: `upload_content({ filename: "diagram.svg", content_text: "<svg...>" })` or `content_base64`
        - Re-host external links: `upload_remote_url({ urls: [...], destination?: "...", link_format: "url" })`
        - Search history (including iPhone/iPad uploads synced via iCloud): `search_history({ query: "...", file_type: "images" })`
        - Migrate an old record to another destination: `reupload_record({ record_id: "...", destination: "..." })`

        ## Using via `upic` CLI (Zero-overhead fallback for coding agents)

        ```bash
        # First-time local login (saves ~/.config/upic/connection.json with 0600 permissions)
        upic login --token <token-from-uPic-Settings>

        # Inspect status & destinations
        upic status --json
        upic destinations --json

        # Upload one or more local files (streams directly to uPic, works in any folder)
        upic upload ./assets/shot1.png ./assets/shot2.png --target "Blog R2" --format url --json

        # Re-host remote image URLs
        upic rehost "https://example.com/pic.png" --format markdown --json

        # Search history for reusable links
        upic history --query "diagram" --type images --limit 10 --json
        ```
        """
    }
}
