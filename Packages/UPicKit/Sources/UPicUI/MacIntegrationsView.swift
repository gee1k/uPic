#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import UPicDomain
import UPicLocalization
import UniformTypeIdentifiers

/// Keeps menu commands on the same upload flow as the workspace.
public struct MacRemoteURLUploadSheet: View {
    private let model: AppModel
    private let onRequirePro: () -> Void

    public init(model: AppModel, onRequirePro: @escaping () -> Void) {
        self.model = model
        self.onRequirePro = onRequirePro
    }

    public var body: some View {
        RemoteURLUploadSheet(model: model, initialDestinationID: model.selectedDestinationID, onRequirePro: onRequirePro)
    }
}

/// Coordinates in-process verification when macOS Settings → Integrations runs
/// the installed Apple Shortcut via `/usr/bin/shortcuts run`.
///
/// Inside an App Sandboxed process, `/usr/bin/shortcuts` inherits the app's
/// sandbox and cannot write its intermediate text coercion file to
/// `group.com.apple.shortcuts.storage.ShortcutsCommandLine`, so CLI `-o` output
/// is silently dropped even though the Shortcut ran `UploadToUPic`. Matching the
/// active test probe inside `UploadToUPic` verifies the real Shortcut handoff
/// end-to-end while routing the upload through `DestinationTestUploader` (no
/// history/notification noise and automatic remote cleanup when supported).
public final class MacShortcutTestProbe: @unchecked Sendable {
    public enum Outcome: Equatable, Sendable {
        case succeeded(DestinationTestOutcome)
        case failed(String)
    }

    public static let shared = MacShortcutTestProbe()

    private struct ActiveSession {
        let token: UUID
        let filename: String
        let expectedStem: String
        let expectedSHA256: String
        let expiresAt: Date?
        var claimed = false
        var cancelled = false
        var outcome: Outcome?

        func isActive(at current: Date) -> Bool {
            guard !claimed, !cancelled else { return false }
            if let expiresAt {
                return current <= expiresAt
            }
            return true
        }
    }

    private let lock = NSLock()
    private var active: ActiveSession?
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { .now }) {
        self.now = now
    }

    func begin(
        filename: String,
        expectedSHA256: String = DestinationTestUploader.samplePNGSHA256,
        ttl: TimeInterval? = nil
    ) -> UUID {
        let token = UUID()
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        lock.withLock {
            active = ActiveSession(
                token: token,
                filename: filename,
                expectedStem: stem,
                expectedSHA256: expectedSHA256.lowercased(),
                expiresAt: ttl.map { now().addingTimeInterval($0) }
            )
        }
        return token
    }

    public func mightMatch(filename: String) -> Bool {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let current = now()
        return lock.withLock {
            guard let session = active, session.isActive(at: current) else {
                return false
            }
            return filename == session.filename || (!stem.isEmpty && stem == session.expectedStem)
        }
    }

    public func claimIfMatching(filename: String, sha256: String) -> UUID? {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let normalizedSHA = sha256.lowercased()
        let current = now()
        return lock.withLock {
            guard var session = active, session.isActive(at: current) else {
                return nil
            }
            let nameMatches = filename == session.filename || (!stem.isEmpty && stem == session.expectedStem)
            guard nameMatches, normalizedSHA == session.expectedSHA256 else {
                return nil
            }
            session.claimed = true
            active = session
            return session.token
        }
    }

    public func isCancelled(_ token: UUID) -> Bool {
        lock.withLock {
            guard let session = active, session.token == token else { return true }
            return session.cancelled
        }
    }

    public func recordSuccess(_ token: UUID, outcome: DestinationTestOutcome) {
        lock.withLock {
            guard var session = active, session.token == token, !session.cancelled else { return }
            session.outcome = .succeeded(outcome)
            active = session
        }
    }

    public func recordFailure(_ token: UUID, message: String) {
        lock.withLock {
            guard var session = active, session.token == token, !session.cancelled else { return }
            session.outcome = .failed(message)
            active = session
        }
    }

    func finish(_ token: UUID) -> Outcome? {
        lock.withLock {
            guard let session = active, session.token == token else { return nil }
            active = nil
            return session.outcome
        }
    }

    func cancel(_ token: UUID) {
        lock.withLock {
            guard var session = active, session.token == token else { return }
            session.cancelled = true
            active = nil
        }
    }
}

enum MacIntegrationTools {
    static let defaultInstalledScriptPath = "/Applications/uPic.app/Contents/Resources/upic-upload.sh"
    static let defaultExportFilename = "upic-upload.sh"
    static let defaultShortcutsCLIPath = "/usr/bin/shortcuts"
    /// Matches `upic-upload.sh` auto-detection order verbatim.
    static let supportedShortcutNames = ["Upload with uPic", "\u{901A}\u{8FC7} uPic \u{4E0A}\u{4F20}"]

    static func bundledScriptURL(bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "upic-upload", withExtension: "sh")
    }

    static func scriptPath(bundle: Bundle = .main) -> String {
        guard let url = bundledScriptURL(bundle: bundle) else {
            return defaultInstalledScriptPath
        }
        let path = url.path
        if path.contains("/DerivedData/") || path.contains("/Build/Products/") || path.contains("/var/folders/") || path.contains("/.build/") {
            return defaultInstalledScriptPath
        }
        return path
    }

    static func shellQuoted(_ path: String) -> String {
        let safe = path.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "/" || scalar == "." || scalar == "_" || scalar == "-"
        }
        guard !safe || path.isEmpty else { return path }
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    static func customCommand(bundle: Bundle = .main) -> String {
        "/bin/bash \(shellQuoted(scriptPath(bundle: bundle)))"
    }

    static func shortcutResourceName(for locale: Locale) -> String {
        // Bundled resource filenames match upic-upload.sh auto-detection:
        // "通过 uPic 上传.shortcut" (zh) and "Upload with uPic.shortcut" (en).
        locale.language.languageCode?.identifier == "zh" ? "\u{901A}\u{8FC7} uPic \u{4E0A}\u{4F20}" : "Upload with uPic"
    }

    static func bundledShortcutURL(for locale: Locale, bundle: Bundle = .main) -> URL? {
        if let localized = bundle.url(forResource: shortcutResourceName(for: locale), withExtension: "shortcut") {
            return localized
        }
        return bundle.url(forResource: "Upload with uPic", withExtension: "shortcut")
    }

    static func writeExecutableScript(_ content: String, to destination: URL) throws {
        guard let data = content.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try data.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
    }

    static func resolveInstalledShortcutName(from listOutput: String) -> String? {
        let installed = Set(
            listOutput
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        return supportedShortcutNames.first(where: { installed.contains($0) })
    }

    @concurrent
    static func runShortcutTestUpload(
        locale: Locale = .current,
        shortcutsPath: String = defaultShortcutsCLIPath,
        probe: MacShortcutTestProbe = .shared,
        environment: [String: String]? = nil,
        fileManager: FileManager = .default
    ) async throws -> DestinationTestOutcome {
        try Task.checkCancellation()
        guard fileManager.isExecutableFile(atPath: shortcutsPath) else {
            throw UPicError.message(L10n.tr("未找到系统“快捷指令”命令行工具。"))
        }

        let listOutput = try await runProcess(
            executablePath: shortcutsPath,
            arguments: ["list"],
            environment: environment,
            captureStdout: true
        )
        try Task.checkCancellation()

        if listOutput.exitCode != 0 {
            let trimmedStderr = listOutput.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedStderr.isEmpty {
                throw UPicError.message(trimmedStderr)
            }
            throw UPicError.message(L10n.tr("测试上传失败（退出码 \(listOutput.exitCode)）。"))
        }

        guard let shortcutName = resolveInstalledShortcutName(from: listOutput.stdout) else {
            let expectedName = shortcutResourceName(for: locale)
            throw UPicError.message(L10n.tr("未检测到快捷指令“\(expectedName)”，请先点击“一键添加快捷指令”。"))
        }

        let testID = UUID()
        let shortID = String(testID.uuidString.lowercased().prefix(8))
        let workspace = try DestinationTestUploader.makePrivateWorkspace(prefix: "uPicIntegrationTest-")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let filename = "upic-test-\(shortID).png"
        let pngURL = try DestinationTestUploader.writeTestPNG(named: filename, in: workspace)
        try Task.checkCancellation()

        let token = probe.begin(filename: filename)
        var finished = false
        defer {
            if !finished {
                probe.cancel(token)
            }
        }

        let runOutput = try await runProcess(
            executablePath: shortcutsPath,
            arguments: ["run", shortcutName, "-i", pngURL.path],
            environment: environment,
            captureStdout: false
        )
        try Task.checkCancellation()

        finished = true
        let probeOutcome = probe.finish(token)
        return try interpretShortcutTestResult(
            shortcutName: shortcutName,
            exitCode: runOutput.exitCode,
            stderr: runOutput.stderr,
            probeOutcome: probeOutcome
        )
    }

    static func interpretShortcutTestResult(
        shortcutName: String,
        exitCode: Int32,
        stderr: String,
        probeOutcome: MacShortcutTestProbe.Outcome?
    ) throws -> DestinationTestOutcome {
        let trimmedStderr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)

        switch probeOutcome {
        case .succeeded(let outcome):
            if exitCode == 0 || trimmedStderr.isEmpty {
                return outcome
            }
            throw UPicError.message(trimmedStderr)
        case .failed(let message):
            throw UPicError.message(message)
        case nil:
            if exitCode != 0 {
                if !trimmedStderr.isEmpty {
                    throw UPicError.message(trimmedStderr)
                }
                throw UPicError.message(L10n.tr("测试上传失败（退出码 \(exitCode)）。"))
            }
            throw UPicError.message(L10n.tr("快捷指令“\(shortcutName)”已运行，但未触发 uPic 上传，请点击“一键添加快捷指令”重新添加。"))
        }
    }

    private struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ newValue: Data) {
            lock.withLock { data = newValue }
        }

        func value() -> Data {
            lock.withLock { data }
        }
    }

    private final class ProcessController: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func start(_ process: Process) throws -> Bool {
            lock.lock()
            if cancelled {
                lock.unlock()
                return false
            }
            self.process = process
            lock.unlock()
            do {
                try process.run()
            } catch {
                lock.withLock { self.process = nil }
                throw error
            }
            if isCancelled && process.isRunning {
                process.terminate()
            }
            return true
        }

        func cancel() {
            let running = lock.withLock { () -> Process? in
                cancelled = true
                return process
            }
            if let running, running.isRunning {
                running.terminate()
            }
        }

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func finish() {
            lock.withLock { process = nil }
        }
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        captureStdout: Bool
    ) async throws -> ProcessOutput {
        try Task.checkCancellation()
        let controller = ProcessController()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments
                if let environment { process.environment = environment }
                process.standardInput = FileHandle.nullDevice

                let stdoutPipe = captureStdout ? Pipe() : nil
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe ?? FileHandle.nullDevice
                process.standardError = stderrPipe

                let stdoutBox = LockedData()
                let stderrBox = LockedData()
                let readGroup = DispatchGroup()
                // Enter for active pipe readers before launching so a fast-exiting child
                // cannot trigger `readGroup.notify` before the readers are scheduled.
                if stdoutPipe != nil { readGroup.enter() }
                readGroup.enter()

                process.terminationHandler = { terminated in
                    readGroup.notify(queue: .global(qos: .utility)) {
                        controller.finish()
                        if controller.isCancelled {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        let outText = String(data: stdoutBox.value(), encoding: .utf8) ?? ""
                        let errText = String(data: stderrBox.value(), encoding: .utf8) ?? ""
                        continuation.resume(returning: ProcessOutput(
                            exitCode: terminated.terminationStatus,
                            stdout: outText,
                            stderr: errText
                        ))
                    }
                }

                do {
                    let started = try controller.start(process)
                    guard started else {
                        if stdoutPipe != nil { readGroup.leave() }
                        readGroup.leave()
                        try? stdoutPipe?.fileHandleForReading.close()
                        try? stdoutPipe?.fileHandleForWriting.close()
                        try? stderrPipe.fileHandleForReading.close()
                        try? stderrPipe.fileHandleForWriting.close()
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    try? stdoutPipe?.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()

                    if let stdoutPipe {
                        DispatchQueue.global(qos: .utility).async {
                            defer { readGroup.leave() }
                            if let data = try? stdoutPipe.fileHandleForReading.readToEnd() {
                                stdoutBox.set(data)
                            }
                            try? stdoutPipe.fileHandleForReading.close()
                        }
                    }
                    DispatchQueue.global(qos: .utility).async {
                        defer { readGroup.leave() }
                        if let data = try? stderrPipe.fileHandleForReading.readToEnd() {
                            stderrBox.set(data)
                        }
                        try? stderrPipe.fileHandleForReading.close()
                    }
                } catch {
                    if stdoutPipe != nil { readGroup.leave() }
                    readGroup.leave()
                    controller.finish()
                    try? stdoutPipe?.fileHandleForReading.close()
                    try? stdoutPipe?.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            controller.cancel()
        }
    }
}

struct MacIntegrationsView: View {
    let model: AppModel
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var automation = MacAutomationController.shared
    @State private var section: SectionTab = .aiAndCLI
    @State private var showingTyporaSetup = false
    @State private var copiedID: String?
    @State private var shortcutStatus: (message: String, isError: Bool)?
    @State private var exportStatus: (message: String, isError: Bool)?
    @State private var clearCopiedTask: Task<Void, Never>?
    @State private var testingShortcut = false
    @State private var shortcutTestTask: Task<Void, Never>?
    @State private var shortcutTestRunID = UUID()

    private enum SectionTab: String, CaseIterable, Identifiable {
        case aiAndCLI
        case thirdParty
        case systemAutomation

        var id: Self { self }
        var title: String {
            switch self {
            case .aiAndCLI: L10n.tr("AI 与 CLI")
            case .thirdParty: L10n.tr("第三方应用")
            case .systemAutomation: L10n.tr("系统自动化")
            }
        }
    }

    private var uploadCommand: String {
        MacIntegrationTools.customCommand()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L10n.tr("集成方式"), selection: $section) {
                ForEach(SectionTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityIdentifier("integrations.sectionPicker")

            switch section {
            case .aiAndCLI:
                MacAIAutomationView(model: model)
            case .thirdParty:
                if !automation.configuration.enabled {
                    thirdPartyPrerequisiteCard
                }
                officialExtensionsCard
                typoraCard
                guideLinkCard
            case .systemAutomation:
                shortcutsCard
                urlSchemeCard
                bundledScriptCard
            }
        }
        .onAppear {
            automation.attach(model: model)
        }
        .onDisappear {
            clearCopiedTask?.cancel()
            cancelShortcutTest(clearStatus: false)
        }
    }

    // MARK: - Third-Party Apps Tab

    private var thirdPartyPrerequisiteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                MacSettingsBadge(symbol: "info.circle.fill", color: .orange, size: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("未开启本地服务"))
                        .font(.subheadline.weight(.semibold))
                    Text(L10n.tr("第三方应用上传本地文件需先添加“通过 uPic 上传”快捷指令，或开启本地服务以支持直连上传与按名称指定目标。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    thirdPartyPrerequisiteActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    thirdPartyPrerequisiteActions
                }
            }
            .padding(.leading, 32)

            if let status = shortcutStatus {
                statusBanner(status.message, isError: status.isError)
                    .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    @ViewBuilder
    private var thirdPartyPrerequisiteActions: some View {
        Button {
            installShortcut()
        } label: {
            Label(L10n.tr("一键添加快捷指令"), systemImage: "plus.circle.fill")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.thirdPartyAddShortcut")

        Button(L10n.tr("前往开启本地服务")) {
            withAnimation(.easeOut(duration: 0.16)) {
                section = .aiAndCLI
            }
        }
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.openLocalService")
    }

    private var typoraCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showingTyporaSetup.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    MacSettingsBadge(symbol: "doc.text.fill", color: UPicTheme.brandAzure, size: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Typora")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.tr("通过 Custom Command 填入内置命令，粘贴图片自动上传。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: showingTyporaSetup ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 46)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
            .padding(4)
            .accessibilityIdentifier("integrations.typoraToggle")
            .accessibilityValue(showingTyporaSetup ? L10n.tr("已展开") : L10n.tr("已折叠"))

            if showingTyporaSetup {
                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("在 Typora 的“设置 → 图像 → 上传服务”中选择 Custom Command，并填入以下命令："))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    commandBox(id: "typora-command", text: uploadCommand)

                    Text(
                        automation.configuration.enabled
                            ? L10n.tr("已开启本地服务：完成一次 upic login 后直连上传并支持 -t \"目标名称\"；未登录时自动回退“通过 uPic 上传”快捷指令。")
                            : L10n.tr("可追加 -s \"快捷指令名称\" 使用自定义快捷指令指定上传目标。")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    private var officialExtensionsCard: some View {
        card(
            title: L10n.tr("官方扩展"),
            symbol: "square.grid.2x2.fill",
            color: .indigo,
            headerBottomPadding: 12,
            trailing: {
                if automation.configuration.enabled {
                    MacMetadataPill(
                        text: L10n.tr("本地服务直连"),
                        symbol: "bolt.fill",
                        tint: .green,
                        prominent: true
                    )
                    .fixedSize()
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 0) {
                Divider().padding(.horizontal, 16)
                extensionRow(
                    title: "Obsidian",
                    detail: L10n.tr("插件市场搜“uPic”，支持自动上传与按库指定目标。"),
                    symbol: "puzzlepiece.extension.fill",
                    color: .purple,
                    guideURL: UPicWebsite.obsidianPluginGuide(for: locale),
                    guideID: "integrations.obsidianGuide",
                    downloadURL: UPicWebsite.obsidianPluginReleases,
                    downloadID: "integrations.obsidianDownload"
                )
                Divider().padding(.horizontal, 16)
                extensionRow(
                    title: "Raycast",
                    detail: L10n.tr("Raycast Store 搜“uPic”，含访达与剪贴板等 5 项命令。"),
                    symbol: "bolt.circle.fill",
                    color: .red,
                    guideURL: UPicWebsite.raycastExtensionGuide(for: locale),
                    guideID: "integrations.raycastGuide",
                    downloadURL: UPicWebsite.integrationsReleases,
                    downloadID: "integrations.raycastDownload"
                )
                Divider().padding(.horizontal, 16)
                extensionRow(
                    title: "Alfred",
                    detail: L10n.tr("导入工作流（Alfred 5 / 6），支持快捷词与多文件。"),
                    symbol: "bolt.horizontal.circle.fill",
                    color: .orange,
                    guideURL: UPicWebsite.alfredWorkflowGuide(for: locale),
                    guideID: "integrations.alfredGuide",
                    downloadURL: UPicWebsite.integrationsReleases,
                    downloadID: "integrations.alfredDownload"
                )
            }
            .padding(.bottom, 4)
        }
    }

    private func extensionRow(
        title: String,
        detail: String,
        symbol: String,
        color: Color,
        guideURL: URL,
        guideID: String,
        downloadURL: URL,
        downloadID: String
    ) -> some View {
        let info = extensionRowInfo(title: title, detail: detail, symbol: symbol, color: color)
        let buttons = extensionRowButtons(guideURL: guideURL, guideID: guideID, downloadURL: downloadURL, downloadID: downloadID)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                info
                Spacer(minLength: 8)
                buttons
            }
            VStack(alignment: .leading, spacing: 8) {
                info
                buttons.padding(.leading, 34)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func extensionRowInfo(title: String, detail: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            MacSettingsBadge(symbol: symbol, color: color, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func extensionRowButtons(
        guideURL: URL,
        guideID: String,
        downloadURL: URL,
        downloadID: String
    ) -> some View {
        HStack(spacing: 8) {
            Link(destination: guideURL) {
                Label(L10n.tr("使用说明"), systemImage: "arrow.up.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier(guideID)

            Link(destination: downloadURL) {
                Label(L10n.tr("下载"), systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier(downloadID)
        }
    }

    // MARK: - System Automation Tab (Independent of Local Service)

    private var shortcutsCard: some View {
        card(title: L10n.tr("Apple 快捷指令"), symbol: "square.stack.3d.up.fill", color: UPicTheme.brandAzure) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("添加预置的“通过 uPic 上传”快捷指令，可用于访达快速操作、系统自动化工作流，或在未开启本地服务时作为上传通道。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        shortcutActions
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        shortcutActions
                    }
                }

                if testingShortcut {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.tr("正在测试上传…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(L10n.tr("停止测试")) {
                            cancelShortcutTest(clearStatus: true)
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityIdentifier("integrations.cancelTestUpload")
                    }
                    .accessibilityIdentifier("integrations.testUpload.status")
                } else if let status = shortcutStatus {
                    statusBanner(status.message, isError: status.isError)
                        .accessibilityIdentifier("integrations.shortcutStatus")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    private var urlSchemeCard: some View {
        card(title: L10n.tr("URL Scheme（upic://）"), symbol: "link.circle.fill", color: .teal) {
            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.tr("适用于 BetterTouchTool、Keyboard Maestro、自定义 Quicklink 或本地脚本，打开链接即可触发上传。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 10)

                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    copyRow(id: "url-clipboard", title: L10n.tr("上传剪贴板"), value: "upic://upload-clipboard")
                    copyRow(id: "url-screenshot", title: L10n.tr("截图并上传"), value: "upic://screenshot")
                    copyRow(id: "url-remote", title: L10n.tr("转存网络链接"), value: "upic://upload-url?url={query}")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    private var bundledScriptCard: some View {
        card(title: L10n.tr("内置上传脚本（upic-upload.sh）"), symbol: "scroll.fill", color: .indigo) {
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    automation.configuration.enabled
                        ? L10n.tr("供 Shell 脚本、Hazel 或外部工具调用；完成一次 upic login 后即可直连本地服务，否则需先在上方添加快捷指令：")
                        : L10n.tr("供 Shell 脚本、Hazel 或外部工具调用；当前未开启本地服务，使用前请先在上方添加“通过 uPic 上传”快捷指令：")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                commandBox(id: "system-bundled-script", text: uploadCommand)

                Button {
                    exportScript()
                } label: {
                    Label(L10n.tr("导出上传脚本…"), systemImage: "square.and.arrow.down")
                }
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("integrations.exportStandard")

                if let status = exportStatus {
                    statusBanner(status.message, isError: status.isError)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder
    private var shortcutActions: some View {
        Button {
            installShortcut()
        } label: {
            Label(L10n.tr("一键添加快捷指令"), systemImage: "plus.circle.fill")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.addShortcut")

        Button(L10n.tr("打开快捷指令")) {
            openShortcutsApp()
        }
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.openShortcuts")

        Button {
            runShortcutTestUpload()
        } label: {
            Label(L10n.tr("测试上传"), systemImage: "paperplane")
        }
        .controlSize(.small)
        .disabled(testingShortcut)
        .fixedSize()
        .accessibilityIdentifier("integrations.testUpload")
    }

    private var guideLinkCard: some View {
        Button {
            openURL(UPicWebsite.support(for: locale))
        } label: {
            HStack(spacing: 12) {
                MacSettingsBadge(symbol: "book.closed.fill", color: .teal, size: 22)
                Text(L10n.tr("查看完整集成指南"))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)
            .macFlagshipCard(radius: MacTheme.cardRadius)
        }
        .buttonStyle(
            MacCardButtonStyle(
                .surfaceBar,
                cornerRadius: MacTheme.cardRadius,
                hoverTint: UPicTheme.brandAzure
            )
        )
        .accessibilityIdentifier("integrations.onlineGuide")
    }

    // MARK: - Helpers

    private func card<Content: View, Trailing: View>(
        title: String,
        symbol: String,
        color: Color,
        headerBottomPadding: CGFloat = 6,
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
            .padding(.bottom, headerBottomPadding)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    private func commandBox(id: String, text: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            iconCopyButton(id: id, text: text)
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

    private func copyRow(id: String, title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            commandBox(id: id, text: value)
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
        .accessibilityIdentifier("integrations.copy.\(id)")
    }

    private func statusBanner(_ message: String, isError: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.caption)
                .foregroundStyle(isError ? .red : .green)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func installShortcut() {
        cancelShortcutTest(clearStatus: false)
        guard let url = MacIntegrationTools.bundledShortcutURL(for: locale) else {
            shortcutStatus = (
                L10n.tr("未找到内置快捷指令，请手动在“快捷指令”中新建“通过 uPic 上传”。"),
                true
            )
            return
        }
        if NSWorkspace.shared.open(url) {
            shortcutStatus = (
                L10n.tr("请在弹出的“快捷指令”窗口中点击“添加快捷指令”。"),
                false
            )
        } else {
            shortcutStatus = (L10n.tr("无法打开“快捷指令”应用。"), true)
        }
    }

    private func openShortcutsApp() {
        guard let url = URL(string: "shortcuts://"), NSWorkspace.shared.open(url) else {
            shortcutStatus = (L10n.tr("无法打开“快捷指令”应用。"), true)
            return
        }
    }

    private func runShortcutTestUpload() {
        guard !testingShortcut else { return }
        cancelShortcutTest(clearStatus: false)
        let runID = UUID()
        shortcutTestRunID = runID
        testingShortcut = true
        shortcutStatus = nil
        let currentLocale = locale

        shortcutTestTask = Task {
            do {
                let outcome = try await MacIntegrationTools.runShortcutTestUpload(locale: currentLocale)
                guard shortcutTestRunID == runID, !Task.isCancelled else { return }
                testingShortcut = false
                shortcutTestTask = nil
                shortcutStatus = (outcome.statusMessage, false)
            } catch is CancellationError {
                guard shortcutTestRunID == runID else { return }
                testingShortcut = false
                shortcutTestTask = nil
            } catch {
                guard shortcutTestRunID == runID, !Task.isCancelled else { return }
                testingShortcut = false
                shortcutTestTask = nil
                shortcutStatus = (L10n.tr("测试上传失败：\(error.localizedDescription)"), true)
            }
        }
    }

    private func cancelShortcutTest(clearStatus: Bool) {
        shortcutTestRunID = UUID()
        shortcutTestTask?.cancel()
        shortcutTestTask = nil
        testingShortcut = false
        if clearStatus {
            shortcutStatus = nil
        }
    }

    private func exportScript() {
        guard let sourceURL = MacIntegrationTools.bundledScriptURL(),
              let rawSource = try? String(contentsOf: sourceURL, encoding: .utf8) else {
            exportStatus = (L10n.tr("未找到内置上传脚本。"), true)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MacIntegrationTools.defaultExportFilename
        panel.allowedContentTypes = [.shellScript, .plainText]
        panel.allowsOtherFileTypes = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try MacIntegrationTools.writeExecutableScript(rawSource, to: destination)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(destination.path, forType: .string)
            exportStatus = (L10n.tr("已导出并复制路径：\(destination.path)"), false)
        } catch {
            exportStatus = (L10n.tr("导出脚本失败：\(error.localizedDescription)"), true)
        }
    }
}
#endif
