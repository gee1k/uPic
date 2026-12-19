#if os(macOS)
import AppKit
import SwiftUI
import UPicAutomation
import UPicLocalization
import UniformTypeIdentifiers

/// Owns the entire "AI 与 CLI" tab inside macOS Settings → Integrations.
/// Everything in this view depends on uPic's Local Service (`127.0.0.1`), so
/// when Local Service is turned off, only the clean Local Service card is shown.
struct MacAIAutomationView: View {
    let model: AppModel

    @State private var controller = MacAutomationController.shared
    @State private var selectedClient: AutomationClientPreset = .claudeCode
    @State private var selectedTransport: AutomationMCPTransport = .cliStdio
    @State private var portText = ""
    @State private var revealToken = false
    @State private var showingCLICard = false
    @State private var showingClientExamples = false
    @State private var showingSecurityCard = false
    @State private var usedQuickAddFolder = false
    @State private var showingAuditLog = false
    @State private var copiedID: String?
    @State private var clearCopiedTask: Task<Void, Never>?
    @State private var confirmingRotateToken = false
    @State private var exportSkillMessage: (text: String, isError: Bool)?

    private var exampleClients: [AutomationClientPreset] {
        AutomationClientPreset.allCases.filter { $0 != .generic }
    }

    private var effectiveTransport: AutomationMCPTransport {
        selectedClient.resolvedTransport(selectedTransport)
    }

    private var activeSnippet: AutomationClientSnippet {
        ClientConfigGenerator.snippet(
            for: selectedClient,
            transport: effectiveTransport,
            port: controller.effectivePort,
            token: controller.bearerToken
        )
    }

    private var authorizedFolderDetailText: String {
        let count = controller.authorizedFolders.count
        if count == 0 {
            return L10n.tr("尚未添加（仅传入本地文件路径时需要）")
        } else if count == 1 {
            return L10n.tr("已授权 1 个文件夹")
        } else {
            return L10n.tr("已授权 \(count) 个文件夹")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            serviceCard

            if controller.configuration.enabled {
                clientSetupCard
                cliCard
                securityCard
                auditLogCard
            }
        }
        .onAppear {
            controller.attach(model: model)
            portText = String(controller.effectivePort)
            controller.reloadAuditLog()
        }
        .onChange(of: controller.effectivePort) { _, updated in
            portText = String(updated)
        }
        .onDisappear {
            clearCopiedTask?.cancel()
        }
        .confirmationDialog(
            L10n.tr("重置访问密钥？"),
            isPresented: $confirmingRotateToken
        ) {
            Button(L10n.tr("立即重置密钥"), role: .destructive) {
                controller.rotateToken()
            }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: {
            Text(L10n.tr("重置后旧密钥立即失效，已接入的 MCP 客户端、命令行与官方扩展需更新密钥或重新运行 upic login。"))
        }
    }

    // MARK: - 1. Local Service Card

    private var serviceCard: some View {
        card(
            title: L10n.tr("本地服务"),
            symbol: "network",
            color: UPicTheme.brandAzure,
            trailing: {
                MacMetadataPill(
                    text: controller.isRunning
                        ? L10n.tr("运行中 · 127.0.0.1:\(controller.effectivePort)")
                        : L10n.tr("未启用"),
                    symbol: controller.isRunning ? "checkmark.circle.fill" : "pause.circle",
                    tint: controller.isRunning ? .green : .secondary,
                    prominent: controller.isRunning
                )
                .fixedSize()
                .accessibilityIdentifier("ai.serviceStatusPill")
            }
        ) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("启用本地服务"))
                            .font(.callout.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.tr("开启后，可通过 MCP 接入各类 AI 客户端、使用 upic 命令行，并让第三方应用快速直连上传。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle(
                        L10n.tr("启用本地服务"),
                        isOn: Binding(
                            get: { controller.configuration.enabled },
                            set: { value in
                                withAnimation(.easeOut(duration: 0.16)) {
                                    controller.setEnabled(value)
                                }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("ai.serviceToggle")
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 14)

                if controller.configuration.enabled {
                    Divider().padding(.horizontal, 16)

                    adaptiveRow(portLabel, controls: portControls, spacing: 12)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)

                    Divider().padding(.horizontal, 16)

                    VStack(alignment: .leading, spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                tokenRowLabel
                                Spacer(minLength: 8)
                                tokenActions
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                tokenRowLabel
                                HStack(spacing: 8) {
                                    tokenActions
                                }
                            }
                        }

                        if revealToken {
                            Text(controller.bearerToken)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                                )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }

                if let error = controller.lastError {
                    Divider().padding(.horizontal, 16)
                    banner(error, isError: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                } else if controller.configuration.enabled, let test = controller.selfTestStatus {
                    Divider().padding(.horizontal, 16)
                    banner(test.message, isError: test.isError)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
            }
        }
    }

    private var tokenRowLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.tr("访问密钥"))
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("用于流式 HTTP 认证及本机工具登录（upic login）。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func adaptiveRow<Label: View, Controls: View>(_ label: Label, controls: Controls, spacing: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) {
                label
                Spacer(minLength: 8)
                controls
            }
            VStack(alignment: .leading, spacing: 8) {
                label
                controls
            }
        }
    }

    private var portLabel: some View {
        Text(L10n.tr("监听端口"))
            .font(.callout.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var portControls: some View {
        HStack(spacing: 8) {
            TextField("27419", text: $portText)
                .frame(width: 82)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .onSubmit { applyPort() }
                .accessibilityIdentifier("ai.portField")
            Button(L10n.tr("应用")) { applyPort() }
                .controlSize(.small)
                .fixedSize()
                .disabled(UInt16(portText) == nil || UInt16(portText) == controller.effectivePort)
            Button {
                Task { await controller.runSelfTest() }
            } label: {
                if controller.isRunningSelfTest {
                    ProgressView().controlSize(.mini)
                } else {
                    Label(L10n.tr("测试连接"), systemImage: "bolt.horizontal.circle")
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(!controller.isRunning || controller.isRunningSelfTest)
            .accessibilityIdentifier("ai.selfTest")
        }
    }

    @ViewBuilder
    private var tokenActions: some View {
        Button(revealToken ? L10n.tr("隐藏") : L10n.tr("显示")) {
            withAnimation(.easeOut(duration: 0.14)) {
                revealToken.toggle()
            }
        }
        .controlSize(.small)
        .fixedSize()

        Button(copiedID == "token" ? L10n.tr("已复制") : L10n.tr("复制")) {
            copyText(controller.bearerToken, id: "token")
        }
        .controlSize(.small)
        .fixedSize()

        Button(L10n.tr("重置")) {
            confirmingRotateToken = true
        }
        .controlSize(.small)
        .fixedSize()
    }

    // MARK: - 2. MCP Connection Card (Native Flat Rows, Quiet Icon Copy, Help Popover)

    private var clientSetupCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    mcpHeaderTitle
                    Spacer(minLength: 8)
                    mcpTransportPicker
                }
                VStack(alignment: .leading, spacing: 8) {
                    mcpHeaderTitle
                    mcpTransportPicker
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Divider().padding(.horizontal, 16)

            switch selectedTransport {
            case .cliStdio:
                mcpStdioSection
            case .streamableHTTP:
                mcpHTTPSection
            }

            Divider().padding(.horizontal, 16)

            clientExamplesDisclosure

            Divider().padding(.horizontal, 16)

            adaptiveRow(skillLabel, controls: skillControls, spacing: 10)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            if let exportSkillMessage {
                banner(exportSkillMessage.text, isError: exportSkillMessage.isError)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    private var mcpHeaderTitle: some View {
        HStack(spacing: 9) {
            MacSettingsBadge(symbol: "sparkles", color: .indigo, size: 22)
            Text(L10n.tr("MCP 服务接入"))
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            ConfigurationHelp(
                L10n.tr("适用于任意兼容 MCP 的客户端。STDIO 通过命令行桥接并支持上传任意目录文件；流式 HTTP 无需安装命令行，直接连接本机 127.0.0.1 端点。"),
                title: L10n.tr("MCP 服务接入")
            )
        }
    }

    private var mcpTransportPicker: some View {
        Picker(L10n.tr("接入方式"), selection: $selectedTransport) {
            ForEach(AutomationMCPTransport.allCases) { transport in
                Text(transport.displayName).tag(transport)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("ai.transportPicker")
    }

    private var mcpStdioSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("支持任意目录文件（先执行一次 upic login 或配置访问密钥）"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(L10n.tr("安装与登录")) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showingCLICard = true
                            }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .fixedSize()
                        .accessibilityIdentifier("ai.openCLICard")
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("支持任意目录文件（先执行一次 upic login 或配置访问密钥）"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L10n.tr("安装与登录")) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showingCLICard = true
                            }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .fixedSize()
                        .accessibilityIdentifier("ai.openCLICard")
                    }
                }
                singleLineCommandBox(id: "mcp-stdio-upic", text: "upic mcp")
            }

            labeledCodeBlock(
                id: "mcp-stdio-npx",
                label: L10n.tr("免安装直接运行（需 Node.js）"),
                code: "npx -y @upic/mcp"
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var mcpHTTPSection: some View {
        let endpoint = ClientConfigGenerator.mcpEndpoint(port: controller.effectivePort)
        let authHeader = "Authorization: Bearer \(controller.bearerToken)"
        let maskedAuthHeader = "Authorization: Bearer \(maskedToken(controller.bearerToken))"

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                labeledCodeBlock(
                    id: "mcp-http-url",
                    label: L10n.tr("MCP 地址"),
                    code: endpoint
                )
                labeledCodeBlock(
                    id: "mcp-http-auth",
                    label: L10n.tr("认证请求头（复制含完整密钥）"),
                    code: maskedAuthHeader,
                    copyValue: authHeader
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().padding(.horizontal, 16)

            adaptiveRow(httpFolderLabel, controls: httpFolderControls, spacing: 10)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            if usedQuickAddFolder, let error = controller.folderError {
                banner(error, isError: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
        }
    }

    private func sectionSubheader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 16)
            .padding(.top, 11)
            .padding(.bottom, 2)
    }

    private func labeledCodeBlock(
        id: String,
        label: String,
        badge: String? = nil,
        code: String,
        copyValue: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let badge {
                    MacMetadataPill(text: badge, tint: .indigo)
                        .fixedSize()
                }
            }
            singleLineCommandBox(id: id, text: code, copyValue: copyValue)
        }
    }

    private var clientExamplesDisclosure: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showingClientExamples.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("常见客户端配置示例"))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(L10n.tr("Claude Code、Codex、Cursor、Claude Desktop 等配置参考"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: showingClientExamples ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 40)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
            .padding(4)
            .accessibilityIdentifier("ai.clientExamplesToggle")
            .accessibilityValue(showingClientExamples ? L10n.tr("已展开") : L10n.tr("已折叠"))

            if showingClientExamples {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text(L10n.tr("选择客户端"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Picker(L10n.tr("选择客户端"), selection: $selectedClient) {
                            ForEach(exampleClients) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 210, alignment: .trailing)
                        .accessibilityIdentifier("ai.clientPicker")
                    }

                    if selectedTransport == .streamableHTTP && !selectedClient.supportsHTTP {
                        Text(L10n.tr("Claude Desktop 本地配置文件采用 STDIO 方式，以下提供 STDIO 配置示例："))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    snippetBlock(
                        id: "primary-\(selectedClient.rawValue)-\(effectiveTransport.rawValue)",
                        title: activeSnippet.title,
                        subtitle: activeSnippet.subtitle,
                        code: activeSnippet.code
                    )

                    if let altTitle = activeSnippet.alternateTitle, let altCode = activeSnippet.alternateCode {
                        snippetBlock(
                            id: "alt-\(selectedClient.rawValue)-\(effectiveTransport.rawValue)",
                            title: altTitle,
                            subtitle: nil,
                            code: altCode,
                            secondaryHeader: true
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 14)
            }
        }
    }

    private func iconCopyButton(id: String, text: String) -> some View {
        Button {
            copyText(text, id: id)
        } label: {
            Image(systemName: copiedID == id ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12.5, weight: copiedID == id ? .semibold : .medium))
                .foregroundStyle(copiedID == id ? Color.green : Color.secondary)
        }
        .buttonStyle(MacIconButtonStyle(cornerRadius: 7, minSize: 28))
        .help(copiedID == id ? L10n.tr("已复制") : L10n.tr("复制"))
        .accessibilityLabel(copiedID == id ? L10n.tr("已复制") : L10n.tr("复制"))
        .fixedSize()
    }

    private func maskedToken(_ token: String) -> String {
        guard token.count > 16 else { return String(repeating: "•", count: max(token.count, 12)) }
        return "\(token.prefix(12))••••\(token.suffix(4))"
    }

    private var httpFolderLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.tr("授权目录"))
                .font(.callout.weight(.medium))
            Text(authorizedFolderDetailText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var httpFolderControls: some View {
        HStack(spacing: 8) {
            Button {
                chooseAuthorizedFolder(quickAdd: true)
            } label: {
                Label(L10n.tr("添加文件夹…"), systemImage: "plus")
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("ai.quickAddFolder")

            if !controller.authorizedFolders.isEmpty {
                Button(L10n.tr("管理")) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showingSecurityCard = true
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("ai.openSecurityCard")
            }
        }
    }

    private var skillLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.tr("官方 Agent Skill（SKILL.md）"))
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("指导 AI 助手优先检索已有链接、上传文件并保留原文 Markdown 格式。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var skillControls: some View {
        HStack(spacing: 8) {
            Button(copiedID == "skill" ? L10n.tr("已复制") : L10n.tr("复制")) {
                copyText(ClientConfigGenerator.agentSkillMarkdown(), id: "skill")
            }
            .controlSize(.small)
            .fixedSize()

            Button(L10n.tr("导出…")) {
                exportAgentSkill()
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("ai.exportSkill")
        }
    }

    // MARK: - 3. Collapsible CLI Card

    private var cliCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showingCLICard.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    MacSettingsBadge(symbol: "terminal.fill", color: .teal, size: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("upic 命令行（CLI）"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.tr("通过 Homebrew 或 npm 安装，在终端与脚本中上传、转存或检索历史。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: showingCLICard ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 46)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
            .padding(4)
            .accessibilityIdentifier("ai.cliCardToggle")
            .accessibilityValue(showingCLICard ? L10n.tr("已展开") : L10n.tr("已折叠"))

            if showingCLICard {
                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("安装方式"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)

                    labeledCodeBlock(
                        id: "cli-brew-install",
                        label: L10n.tr("Homebrew 原生程序，无需 Node.js"),
                        badge: L10n.tr("推荐"),
                        code: "brew install gee1k/tap/upic"
                    )
                    labeledCodeBlock(
                        id: "cli-npm-install",
                        label: L10n.tr("通过 npm 全局安装（需 Node.js）"),
                        code: "npm install -g @upic/mcp"
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("连接本地服务"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)

                    labeledCodeBlock(
                        id: "cli-login",
                        label: L10n.tr("首次使用在终端执行一次，即可为命令行、MCP 与第三方应用保存本机连接（复制含完整密钥）"),
                        code: ClientConfigGenerator.loginCommand(
                            port: controller.effectivePort,
                            token: controller.bearerToken,
                            maskedToken: maskedToken(controller.bearerToken)
                        ),
                        copyValue: ClientConfigGenerator.loginCommand(
                            port: controller.effectivePort,
                            token: controller.bearerToken
                        )
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("常用命令"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)

                    labeledCodeBlock(id: "cli-upload-default", label: L10n.tr("上传本地文件"), code: "upic upload ./shot.png -f markdown")
                    labeledCodeBlock(id: "cli-upload-target", label: L10n.tr("上传到指定目标"), code: "upic upload ./shot.png -t \"Blog R2\" -f url")
                    labeledCodeBlock(id: "cli-rehost", label: L10n.tr("转存网络链接"), code: "upic rehost \"https://example.com/image.png\"")
                    labeledCodeBlock(id: "cli-history", label: L10n.tr("检索上传历史"), code: "upic history -q \"diagram\" --type images")
                    labeledCodeBlock(id: "cli-destinations", label: L10n.tr("查看上传目标"), code: "upic destinations --json")
                    labeledCodeBlock(id: "cli-mcp", label: L10n.tr("启动 MCP（STDIO）桥接"), code: "upic mcp")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    // MARK: - 4. Collapsible Permissions & Authorized Folders Card

    private var securityCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showingSecurityCard.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    MacSettingsBadge(symbol: "lock.shield.fill", color: .orange, size: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("权限与目录授权"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.tr("管理剪贴板、默认目标、删除权限与授权目录。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: showingSecurityCard ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 46)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
            .padding(4)
            .accessibilityIdentifier("ai.securityCardToggle")
            .accessibilityValue(showingSecurityCard ? L10n.tr("已展开") : L10n.tr("已折叠"))

            if showingSecurityCard {
                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 0) {
                    sectionSubheader(L10n.tr("操作权限"))

                    permissionToggleRow(
                        title: L10n.tr("允许上传剪贴板内容"),
                        detail: L10n.tr("关闭后，AI 客户端与命令行无法读取系统剪贴板。"),
                        isOn: Binding(
                            get: { controller.configuration.permissions.allowClipboardUpload },
                            set: { value in controller.updatePermissions { $0.allowClipboardUpload = value } }
                        ),
                        identifier: "ai.perm.clipboard"
                    )
                    Divider().padding(.horizontal, 16)
                    permissionToggleRow(
                        title: L10n.tr("允许修改默认上传目标与链接格式"),
                        detail: L10n.tr("仅修改默认设置，绝不暴露或更改存储服务凭据。"),
                        isOn: Binding(
                            get: { controller.configuration.permissions.allowConfigurationMutation },
                            set: { value in controller.updatePermissions { $0.allowConfigurationMutation = value } }
                        ),
                        identifier: "ai.perm.config"
                    )
                    Divider().padding(.horizontal, 16)
                    permissionToggleRow(
                        title: L10n.tr("允许删除本地上传历史"),
                        detail: L10n.tr("仅从 uPic 历史中移除，不会删除存储服务中的远端文件。"),
                        isOn: Binding(
                            get: { controller.configuration.permissions.allowHistoryDeletion },
                            set: { value in controller.updatePermissions { $0.allowHistoryDeletion = value } }
                        ),
                        identifier: "ai.perm.historyDelete"
                    )
                    Divider().padding(.horizontal, 16)
                    permissionToggleRow(
                        title: L10n.tr("允许同时删除远端文件"),
                        detail: L10n.tr("高风险操作：允许在支持的存储服务上删除远端文件。"),
                        isOn: Binding(
                            get: { controller.configuration.permissions.allowRemoteDeletion },
                            set: { value in controller.updatePermissions { $0.allowRemoteDeletion = value } }
                        ),
                        disabled: !controller.configuration.permissions.allowHistoryDeletion,
                        identifier: "ai.perm.remoteDelete"
                    )
                    if controller.configuration.permissions.allowRemoteDeletion {
                        Divider().padding(.horizontal, 16)
                        permissionToggleRow(
                            title: L10n.tr("删除远端文件前由 uPic 弹窗确认"),
                            detail: L10n.tr("推荐开启，每次删除远端文件前都会弹窗确认目标与文件名。"),
                            isOn: Binding(
                                get: { controller.configuration.permissions.confirmRemoteDeletion },
                                set: { value in controller.updatePermissions { $0.confirmRemoteDeletion = value } }
                            ),
                            identifier: "ai.perm.confirmRemoteDelete"
                        )
                    }
                }

                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("授权目录"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: 8)
                        Button {
                            chooseAuthorizedFolder()
                        } label: {
                            Label(L10n.tr("添加文件夹…"), systemImage: "plus")
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityIdentifier("ai.addFolder")
                    }

                    Text(L10n.tr("仅通过流式 HTTP 传入本地文件路径时需要；使用 STDIO、upic 命令行或直接传输文件内容时无需配置。已内置敏感凭据保护。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !usedQuickAddFolder, let error = controller.folderError {
                        banner(error, isError: true)
                    }

                    if controller.authorizedFolders.isEmpty {
                        Text(L10n.tr("尚未添加授权目录。通过流式 HTTP 上传本地文件时，可在此添加博客或项目目录。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(controller.authorizedFolders.enumerated()), id: \.element.id) { index, folder in
                                if index > 0 { Divider() }
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(.teal)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(folder.displayName)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                        Text(folder.path)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 8)
                                    Button(role: .destructive) {
                                        usedQuickAddFolder = false
                                        controller.removeAuthorizedFolder(id: folder.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12, weight: .medium))
                                    }
                                    .buttonStyle(MacIconButtonStyle(cornerRadius: 6, minSize: 26))
                                    .help(L10n.tr("移除授权目录"))
                                    .accessibilityLabel(L10n.tr("移除授权目录"))
                                    .fixedSize()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                            }
                        }
                        .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 11)
                .padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    private func permissionToggleRow(
        title: String,
        detail: String,
        isOn: Binding<Bool>,
        disabled: Bool = false,
        identifier: String
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(disabled)
                .fixedSize()
                .accessibilityIdentifier(identifier)
        }
        .opacity(disabled ? 0.55 : 1)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 5. Collapsible Audit Log Card

    private var auditLogCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showingAuditLog.toggle()
                    if showingAuditLog { controller.reloadAuditLog() }
                }
            } label: {
                HStack(spacing: 10) {
                    MacSettingsBadge(symbol: "list.bullet.rectangle.portrait.fill", color: .gray, size: 22)
                    Text(L10n.tr("最近调用记录"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    MacMetadataPill(text: "\(controller.auditEntries.count)")
                        .fixedSize()
                    Image(systemName: showingAuditLog ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 40)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
            .padding(4)
            .accessibilityIdentifier("ai.auditLogToggle")
            .accessibilityValue(showingAuditLog ? L10n.tr("已展开") : L10n.tr("已折叠"))

            if showingAuditLog {
                Divider().padding(.horizontal, 16)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.tr("仅保存在本机，最多保留最近 100 条本地服务调用记录。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if !controller.auditEntries.isEmpty {
                            Button(L10n.tr("清空记录")) {
                                controller.clearAuditLog()
                            }
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }

                    if controller.auditEntries.isEmpty {
                        Text(L10n.tr("暂无调用记录。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        VStack(spacing: 6) {
                            ForEach(controller.auditEntries.prefix(20)) { entry in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(entry.succeeded ? .green : .orange)
                                    Text(entry.tool)
                                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                                    if !entry.summary.isEmpty && entry.summary != entry.tool {
                                        Text(entry.summary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 6)
                                    Text("\(entry.source) · \(entry.durationMs)ms")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .monospacedDigit()
                                        .fixedSize()
                                }
                            }
                        }
                        .padding(10)
                        .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    // MARK: - Helpers & Subviews

    private func card<Content: View, Trailing: View>(
        title: String,
        symbol: String,
        color: Color,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                MacSettingsBadge(symbol: symbol, color: color, size: 22)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    @ViewBuilder
    private func snippetBlock(
        id: String,
        title: String,
        subtitle: String?,
        code: String,
        secondaryHeader: Bool = false
    ) -> some View {
        let isSingleLine = !code.contains("\n")

        VStack(alignment: .leading, spacing: 6) {
            if isSingleLine {
                Text(title)
                    .font(secondaryHeader ? .caption.weight(.medium) : .callout.weight(.semibold))
                    .foregroundStyle(secondaryHeader ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                singleLineCommandBox(id: id, text: code)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(secondaryHeader ? .caption.weight(.medium) : .callout.weight(.semibold))
                            .foregroundStyle(secondaryHeader ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    copyButton(id: id, text: code)
                }

                Text(code)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                    )
            }
        }
    }

    private func singleLineCommandBox(id: String, text: String, copyValue: String? = nil) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            iconCopyButton(id: id, text: copyValue ?? text)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
    }

    private func copyButton(id: String, text: String) -> some View {
        Button {
            copyText(text, id: id)
        } label: {
            Label(
                copiedID == id ? L10n.tr("已复制") : L10n.tr("复制"),
                systemImage: copiedID == id ? "checkmark" : "doc.on.doc"
            )
        }
        .controlSize(.small)
        .fixedSize()
    }

    private func banner(_ message: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
            Text(message)
                .font(.caption)
                .foregroundStyle(isError ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func applyPort() {
        guard let parsed = UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return
        }
        controller.updatePort(parsed)
    }

    private func copyText(_ text: String, id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedID = id
        clearCopiedTask?.cancel()
        clearCopiedTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled, copiedID == id {
                copiedID = nil
            }
        }
    }

    private func chooseAuthorizedFolder(quickAdd: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("允许访问")
        panel.message = L10n.tr("选择允许 AI 客户端通过 uPic 上传文件的本地文件夹。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        usedQuickAddFolder = quickAdd
        controller.addAuthorizedFolder(url: url)
    }

    private func exportAgentSkill() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SKILL.md"
        panel.allowedContentTypes = [.plainText]
        panel.message = L10n.tr("导出 uPic 官方 Agent Skill，可放入 Claude Code、Codex、Cursor 等客户端的 skills 目录。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(ClientConfigGenerator.agentSkillMarkdown().utf8).write(to: url, options: .atomic)
            exportSkillMessage = (L10n.tr("已导出 SKILL.md 到 \(url.path)。"), false)
        } catch {
            exportSkillMessage = (L10n.tr("导出失败：\(error.localizedDescription)"), true)
        }
    }
}
#endif
