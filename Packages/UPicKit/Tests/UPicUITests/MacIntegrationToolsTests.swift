#if os(macOS)
import Foundation
import Testing
@testable import UPicDomain
@testable import UPicUI

@Suite("MacIntegrationTools")
struct MacIntegrationToolsTests {
    @Test func shellQuotingPreservesCleanPathsAndEscapesSpacesAndQuotes() {
        #expect(
            MacIntegrationTools.shellQuoted("/Applications/uPic.app/Contents/Resources/upic-upload.sh")
                == "/Applications/uPic.app/Contents/Resources/upic-upload.sh"
        )
        #expect(
            MacIntegrationTools.shellQuoted("/Users/test user/My Apps/uPic.app/upic-upload.sh")
                == "'/Users/test user/My Apps/uPic.app/upic-upload.sh'"
        )
        #expect(
            MacIntegrationTools.shellQuoted("/tmp/o'brien/upic-upload.sh")
                == "'/tmp/o'\\''brien/upic-upload.sh'"
        )
    }

    @Test func customCommandUsesBashAndDefaultPathOutsideAppBundle() {
        #expect(
            MacIntegrationTools.customCommand(bundle: .main)
                == "/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh"
        )
    }

    @Test func shortcutResourceNameMatchesLocale() {
        #expect(MacIntegrationTools.shortcutResourceName(for: Locale(identifier: "zh-Hans")) == "通过 uPic 上传")
        #expect(MacIntegrationTools.shortcutResourceName(for: Locale(identifier: "en-US")) == "Upload with uPic")
    }

    @Test func defaultExportFilenameMatchesBundledHelper() {
        #expect(MacIntegrationTools.defaultExportFilename == "upic-upload.sh")
    }

    @Test func writeExecutableScriptSetsPosixExecuteBits() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let target = tempDir.appendingPathComponent("upic-upload.sh")
        try MacIntegrationTools.writeExecutableScript("#!/usr/bin/env bash\necho ok\n", to: target)

        let attrs = try FileManager.default.attributesOfItem(atPath: target.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o755)
        let text = try String(contentsOf: target, encoding: .utf8)
        #expect(text.contains("echo ok"))
    }

    @Test func bundledScriptAndShortcutGeneratorPreserveShortcutsCLIOutputContract() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MacIntegrationToolsTests.swift -> UPicUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // UPicKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let scriptText = try String(
            contentsOf: repoRoot.appendingPathComponent("Scripts/upic-upload.sh"),
            encoding: .utf8
        )
        #expect(scriptText.contains("--output-type public.plain-text"))
        #expect(!scriptText.contains("public.utf8-plain-text"))

        let generatorText = try String(
            contentsOf: repoRoot.appendingPathComponent("Scripts/generate-shortcuts.py"),
            encoding: .utf8
        )
        #expect(generatorText.contains("is.workflow.actions.text.combine"))
        #expect(generatorText.contains("is.workflow.actions.output"))
    }

    @Test func parseTestUploadOutputHandlesURLsAndErrors() throws {
        #expect(
            try MacIntegrationTools.parseTestUploadOutput(
                exitCode: 0,
                stdout: "\n  https://cdn.example.invalid/upic-test.png \n",
                stderr: ""
            ) == "https://cdn.example.invalid/upic-test.png"
        )

        #expect(throws: UPicError.self) {
            try MacIntegrationTools.parseTestUploadOutput(exitCode: 0, stdout: "not a url", stderr: "")
        }

        do {
            _ = try MacIntegrationTools.parseTestUploadOutput(
                exitCode: 1,
                stdout: "",
                stderr: "upic-upload: ensure the \"Upload with uPic\" Shortcut is added\n"
            )
            Issue.record("Expected failure for exit code 1")
        } catch {
            #expect(error.localizedDescription.contains("Upload with uPic"))
        }

        do {
            _ = try MacIntegrationTools.parseTestUploadOutput(exitCode: 127, stdout: "", stderr: "")
            Issue.record("Expected failure for exit code 127")
        } catch {
            #expect(error.localizedDescription.contains("127"))
        }
    }

    @Test func runTestUploadPassesValidPNGAndCleansUpTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacIntTest-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let marker = tempDir.appendingPathComponent("received_path.txt")
        let mockScript = tempDir.appendingPathComponent("mock-upload.sh")
        let scriptContent = """
        #!/usr/bin/env bash
        set -euo pipefail
        printf '%s' "$1" > '\(marker.path)'
        [[ -f "$1" && -s "$1" ]] || { echo "missing file" >&2; exit 2; }
        header="$(od -An -tx1 -N8 "$1" | tr -d ' \\n')"
        [[ "$header" == "89504e470d0a1a0a" ]] || { echo "not png: $header" >&2; exit 3; }
        printf 'https://cdn.example.invalid/integration-ok.png\\n'
        """
        try scriptContent.write(to: mockScript, atomically: true, encoding: .utf8)

        let uploadedURL = try await MacIntegrationTools.runTestUpload(scriptPath: mockScript.path)
        #expect(uploadedURL == "https://cdn.example.invalid/integration-ok.png")

        let tempFilePath = try String(contentsOf: marker, encoding: .utf8)
        #expect(tempFilePath.hasSuffix(".png"))
        #expect(!FileManager.default.fileExists(atPath: tempFilePath))
        let parentDir = URL(fileURLWithPath: tempFilePath).deletingLastPathComponent().path
        #expect(!FileManager.default.fileExists(atPath: parentDir))
    }

    @Test func runTestUploadReportsStderrDiagnosticAndCleansUpTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacIntErr-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let marker = tempDir.appendingPathComponent("received_path.txt")
        let mockScript = tempDir.appendingPathComponent("mock-fail.sh")
        let scriptContent = """
        #!/usr/bin/env bash
        printf '%s' "$1" > '\(marker.path)'
        echo 'upic-upload: shortcuts failed: shortcut not found' >&2
        exit 1
        """
        try scriptContent.write(to: mockScript, atomically: true, encoding: .utf8)

        do {
            _ = try await MacIntegrationTools.runTestUpload(scriptPath: mockScript.path)
            Issue.record("Expected failure")
        } catch {
            #expect(error.localizedDescription.contains("shortcut not found"))
        }

        let tempFilePath = try String(contentsOf: marker, encoding: .utf8)
        #expect(!FileManager.default.fileExists(atPath: tempFilePath))
    }

    @Test func runTestUploadCancellationTerminatesProcessAndCleansUp() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacIntCancel-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let marker = tempDir.appendingPathComponent("received_path.txt")
        let mockScript = tempDir.appendingPathComponent("mock-slow.sh")
        let scriptContent = """
        #!/usr/bin/env bash
        printf '%s' "$1" > '\(marker.path)'
        exec sleep 30
        """
        try scriptContent.write(to: mockScript, atomically: true, encoding: .utf8)

        let started = ContinuousClock.now
        let task = Task {
            try await MacIntegrationTools.runTestUpload(scriptPath: mockScript.path)
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(ContinuousClock.now - started < .seconds(3))
        if let tempFilePath = try? String(contentsOf: marker, encoding: .utf8), !tempFilePath.isEmpty {
            #expect(!FileManager.default.fileExists(atPath: tempFilePath))
        }
    }
}
#endif
