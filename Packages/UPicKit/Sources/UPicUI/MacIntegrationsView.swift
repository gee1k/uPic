#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import UPicDomain
import UPicLocalization
import UniformTypeIdentifiers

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
        if path.contains("/DerivedData/") || path.contains("/var/folders/") || path.contains("/.build/") {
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
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var copiedID: String?
    @State private var shortcutStatus: (message: String, isError: Bool)?
    @State private var exportStatus: (message: String, isError: Bool)?
    @State private var clearCopiedTask: Task<Void, Never>?
    @State private var testingShortcut = false
    @State private var shortcutTestTask: Task<Void, Never>?
    @State private var shortcutTestRunID = UUID()

    private var uploadCommand: String {
        MacIntegrationTools.customCommand()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            shortcutCard
            obsidianCard
            editorsCard
            raycastCard
            alfredCard
            urlSchemeCard
            guideLinkCard
        }
        .onDisappear {
            clearCopiedTask?.cancel()
            cancelShortcutTest(clearStatus: false)
        }
    }

    private var shortcutCard: some View {
        card(title: L10n.tr("第 1 步：添加快捷指令"), symbol: "square.stack.3d.up.fill", color: .indigo) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("Typora、Obsidian、Raycast、Alfred 文件上传与命令行脚本通过快捷指令将本机文件交给 uPic 上传。"))
                    .font(.callout)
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

    @ViewBuilder
    private var shortcutActions: some View {
        Button {
            installShortcut()
        } label: {
            Label(L10n.tr("一键添加快捷指令"), systemImage: "plus.circle.fill")
        }
        .buttonStyle(.borderedProminent)
        .tint(UPicTheme.brandAzure)
        .fixedSize()
        .accessibilityIdentifier("integrations.addShortcut")

        Button(L10n.tr("打开快捷指令")) {
            openShortcutsApp()
        }
        .fixedSize()
        .accessibilityIdentifier("integrations.openShortcuts")

        Button {
            runShortcutTestUpload()
        } label: {
            Label(L10n.tr("测试上传"), systemImage: "paperplane")
        }
        .disabled(testingShortcut)
        .fixedSize()
        .accessibilityIdentifier("integrations.testUpload")
    }

    private var editorsCard: some View {
        card(title: L10n.tr("Typora 与命令行"), symbol: "doc.text.fill", color: UPicTheme.brandAzure) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("在 Typora（设置 → 图像 → Custom Command）或命令行脚本中粘贴以下命令即可使用："))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                commandBox(id: "typora-command", text: uploadCommand)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 14)

            Divider().padding(.leading, 16)

            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("导出可执行脚本"))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.tr("需要单个可执行脚本路径时，可直接导出并自动赋予执行权限："))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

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
            .padding(.vertical, 14)
        }
    }

    private var obsidianCard: some View {
        card(title: L10n.tr("Obsidian 官方插件"), symbol: "puzzlepiece.extension.fill", color: .purple) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("在 Obsidian 社区插件市场搜索“uPic”安装，支持粘贴或拖入图片自动上传、批量上传本地图片与转存网络图片。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        obsidianLinks
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        obsidianLinks
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder
    private var obsidianLinks: some View {
        Link(destination: UPicWebsite.obsidianPluginGuide(for: locale)) {
            Label(L10n.tr("安装说明"), systemImage: "arrow.up.right")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.obsidianGuide")

        Link(destination: UPicWebsite.obsidianPluginReleases) {
            Label(L10n.tr("手动下载"), systemImage: "arrow.down.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.obsidianDownload")
    }

    private var raycastCard: some View {
        card(title: L10n.tr("Raycast 官方扩展"), symbol: "bolt.circle.fill", color: .red) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("在 Raycast Store 搜索“uPic”（作者 Svend）安装，内置访达选中文件、本地选图、剪贴板、截图与网络链接转存 5 项命令。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        raycastLinks
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        raycastLinks
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder
    private var raycastLinks: some View {
        Link(destination: UPicWebsite.raycastExtensionGuide(for: locale)) {
            Label(L10n.tr("扩展说明"), systemImage: "arrow.up.right")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.raycastGuide")

        Link(destination: UPicWebsite.integrationsReleases) {
            Label(L10n.tr("下载扩展包"), systemImage: "arrow.down.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.raycastDownload")
    }

    private var alfredCard: some View {
        card(title: L10n.tr("Alfred 官方工作流"), symbol: "bolt.horizontal.circle.fill", color: .orange) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("下载 uPic.alfredworkflow 双击导入（兼容 Alfred 5 / 6），内置剪贴板、截图、转存关键词与多文件上传动作。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        alfredLinks
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        alfredLinks
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder
    private var alfredLinks: some View {
        Link(destination: UPicWebsite.integrationsReleases) {
            Label(L10n.tr("下载工作流"), systemImage: "arrow.down.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.alfredDownload")

        Link(destination: UPicWebsite.alfredWorkflowGuide(for: locale)) {
            Label(L10n.tr("使用说明"), systemImage: "arrow.up.right")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("integrations.alfredGuide")
    }

    private var urlSchemeCard: some View {
        card(title: L10n.tr("URL Scheme（upic://）"), symbol: "link.circle.fill", color: .teal) {
            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.tr("适用于 BetterTouchTool、Keyboard Maestro、自定义 Quicklink 或本地脚本，一行链接即可触发上传："))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 12)

                Divider().padding(.leading, 16)
                urlRow(id: "url-clipboard", title: L10n.tr("上传剪贴板"), url: "upic://upload-clipboard")
                Divider().padding(.leading, 16)
                urlRow(id: "url-screenshot", title: L10n.tr("截图并上传"), url: "upic://screenshot")
                Divider().padding(.leading, 16)
                urlRow(id: "url-remote", title: L10n.tr("转存网络链接"), url: "upic://upload-url?url={query}")
            }
            .padding(.bottom, 4)
        }
    }

    private var guideLinkCard: some View {
        Button {
            openURL(UPicWebsite.support(for: locale))
        } label: {
            HStack(spacing: 12) {
                MacSettingsBadge(symbol: "book.closed.fill", color: .teal, size: 24)
                Text(L10n.tr("查看完整集成指南"))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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

    private func card<Content: View>(
        title: String,
        symbol: String,
        color: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                MacSettingsBadge(symbol: symbol, color: color, size: 22)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    private func commandBox(id: String, text: String) -> some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                copyText(text, id: id)
            } label: {
                if copiedID == id {
                    Label(L10n.tr("已复制"), systemImage: "checkmark")
                        .foregroundStyle(.green)
                } else {
                    Label(L10n.tr("复制"), systemImage: "doc.on.doc")
                }
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("integrations.copy.\(id)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func urlRow(id: String, title: String, url: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text(url)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                copyText(url, id: id)
            } label: {
                if copiedID == id {
                    Label(L10n.tr("已复制"), systemImage: "checkmark")
                        .foregroundStyle(.green)
                } else {
                    Text(L10n.tr("复制"))
                }
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("integrations.copy.\(id)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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
