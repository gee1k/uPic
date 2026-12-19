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

    @Test func bundledScriptForwardsFormatsAndNeverDropsTargetOverrides() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("uPic-shell-\(UUID())")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        func stub(_ name: String, _ body: String) throws {
            try MacIntegrationTools.writeExecutableScript("#!/bin/bash\nset -eu\n" + body, to: temp.appendingPathComponent(name))
        }
        try stub("curl", #"""
            [[ "$*" == *"/v1/health"* ]] && exit "$HEALTH"
            [[ "$*" == *"X-UPic-Format: $EXPECTED"* ]] || exit 2
            [[ "$*" == *"X-UPic-Destination: Blog%20R2"* ]] || exit 3
            [[ "$*" == *'X-UPic-Filename: shot%20%221%22.png'* ]] || exit 4
            while [[ "$1" != "-o" ]]; do shift; done
            printf '%s' '{"result":{"items":[{"formattedLink":"<img src=\"https:\/\/cdn.example.com\/a.png\" alt=\"shot \\\"1\\\"\"\/>\n\u96ea","url":"https:\/\/cdn.example.com\/a.png"}]}}' > "$2"
            printf 200
            """#)
        try stub("upic", #"""
            [[ "$*" == "upload --format $EXPECTED --target Blog R2 -- "* ]]
            [[ -z "$(find "$TMPDIR" -name 'upic-upload.*' -type d)" ]]
            printf 'CLI'
            """#)
        try stub("shortcuts", #"""
            touch "$TMPDIR/shortcut-called"
            [[ "$*" == *"--output-type public.plain-text"* ]]
            printf '%s\n' '![shot](<https://cdn.example.com/Screen Shot.png>)' '<https://cdn.example.com/Another Shot.png>'
            """#)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.currentDirectoryURL = temp
        process.environment = ["HOME": temp.path, "TMPDIR": temp.path, "PATH": temp.path + ":/usr/bin:/bin",
                               "UPIC_MCP_TOKEN": "test", "UPIC_NO_AUTO_LAUNCH": "1"]
        process.arguments = ["-ec", #"""
            file='shot "1".png'
            touch "$file"
            for format in markdown html custom keep; do
                export EXPECTED="$format"
                if [[ "$format" == keep ]]; then export EXPECTED=app_default; fi
                result="$(HEALTH=0 /bin/bash "$1" --format "$format" -t 'Blog R2' "$file")"
                [[ "$result" == '<img src="https://cdn.example.com/a.png" alt="shot \"1\""/>'$'\n雪' ]]
                result="$(HEALTH=1 /bin/bash "$1" --format "$format" -t 'Blog R2' "$file")"
                [[ "$result" == CLI ]]
            done
            export UPIC_NO_LOCAL_SERVICE=1
            if /bin/bash "$1" --target Blog "$file" 2>error; then exit 1; fi
            grep -q -- '-t/--target requires.*Local Service.*upic CLI' error
            [[ ! -e shortcut-called ]]
            result="$(/bin/bash "$1" -s Test "$file")"
            [[ "$result" == 'https://cdn.example.com/Screen Shot.png'$'\n''https://cdn.example.com/Another Shot.png' ]]
            """#, "verify-upic", root.appendingPathComponent("Scripts/upic-upload.sh").path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test func resolveInstalledShortcutNameMatchesSupportedOrder() {
        #expect(
            MacIntegrationTools.resolveInstalledShortcutName(from: "Other\n通过 uPic 上传\n")
                == "通过 uPic 上传"
        )
        #expect(
            MacIntegrationTools.resolveInstalledShortcutName(from: "通过 uPic 上传\nUpload with uPic\n")
                == "Upload with uPic"
        )
        #expect(MacIntegrationTools.resolveInstalledShortcutName(from: "Daily Note\n") == nil)
    }

    @Test func shortcutTestProbeMatchesFilenameAndSHAOnceAndHonorsExpiryAndCancellation() {
        final class ClockBox: @unchecked Sendable {
            var current = Date(timeIntervalSince1970: 1_700_000_000)
        }
        let clock = ClockBox()
        let probe = MacShortcutTestProbe(now: { clock.current })

        let token = probe.begin(filename: "upic-test-a1b2c3d4.png", ttl: 30)
        #expect(probe.mightMatch(filename: "upic-test-a1b2c3d4.png"))
        #expect(probe.mightMatch(filename: "upic-test-a1b2c3d4"))
        #expect(!probe.mightMatch(filename: "other.png"))

        // Wrong digest must not claim the active session.
        #expect(probe.claimIfMatching(filename: "upic-test-a1b2c3d4.png", sha256: "0000") == nil)
        #expect(probe.mightMatch(filename: "upic-test-a1b2c3d4.png"))

        // Matching filename + digest claims atomically once.
        let claimed = probe.claimIfMatching(
            filename: "upic-test-a1b2c3d4.png",
            sha256: DestinationTestUploader.samplePNGSHA256.uppercased()
        )
        #expect(claimed == token)
        #expect(!probe.mightMatch(filename: "upic-test-a1b2c3d4.png"))
        #expect(probe.claimIfMatching(filename: "upic-test-a1b2c3d4.png", sha256: DestinationTestUploader.samplePNGSHA256) == nil)

        let expected = DestinationTestOutcome(
            uploadedURL: "https://cdn.example.invalid/upic-test-a1b2c3d4.png",
            displayURL: "https://cdn.example.invalid/upic-test-a1b2c3d4.png",
            remoteID: "obj-1",
            objectKey: "upic-test-a1b2c3d4.png",
            cleanup: .cleanedUp
        )
        probe.recordSuccess(token, outcome: expected)
        #expect(probe.finish(token) == .succeeded(expected))
        #expect(probe.finish(token) == nil)

        // Expired session cannot be claimed.
        let expiredToken = probe.begin(filename: "upic-test-expired.png", ttl: 10)
        clock.current = clock.current.addingTimeInterval(15)
        #expect(!probe.mightMatch(filename: "upic-test-expired.png"))
        #expect(probe.claimIfMatching(filename: "upic-test-expired.png", sha256: DestinationTestUploader.samplePNGSHA256) == nil)
        #expect(probe.finish(expiredToken) == nil)

        // Unbounded (default ttl: nil) session stays active across slow permission prompts until finished.
        let unboundedToken = probe.begin(filename: "upic-test-slow-prompt.png")
        clock.current = clock.current.addingTimeInterval(300)
        #expect(probe.mightMatch(filename: "upic-test-slow-prompt.png"))
        #expect(probe.claimIfMatching(filename: "upic-test-slow-prompt.png", sha256: DestinationTestUploader.samplePNGSHA256) == unboundedToken)
        #expect(probe.finish(unboundedToken) == nil)

        // Cancelled session marks token cancelled and drops late results.
        let cancelledToken = probe.begin(filename: "upic-test-cancel.png", ttl: 30)
        probe.cancel(cancelledToken)
        #expect(probe.isCancelled(cancelledToken))
        probe.recordSuccess(cancelledToken, outcome: expected)
        #expect(probe.finish(cancelledToken) == nil)
    }

    @Test func interpretShortcutTestResultPrefersProbeOutcomeAndClearDiagnostics() throws {
        let outcome = DestinationTestOutcome(
            uploadedURL: "https://cdn.example.invalid/ok.png",
            displayURL: "https://cdn.example.invalid/ok.png",
            remoteID: "id-1",
            objectKey: "ok.png",
            cleanup: .cleanedUp
        )

        #expect(
            try MacIntegrationTools.interpretShortcutTestResult(
                shortcutName: "通过 uPic 上传",
                exitCode: 0,
                stderr: "",
                probeOutcome: .succeeded(outcome)
            ) == outcome
        )

        do {
            _ = try MacIntegrationTools.interpretShortcutTestResult(
                shortcutName: "通过 uPic 上传",
                exitCode: 1,
                stderr: "Error: generic shortcuts failure",
                probeOutcome: .failed("尚未配置默认上传目标。")
            )
            Issue.record("Expected probe failure to take precedence")
        } catch {
            #expect(error.localizedDescription == "尚未配置默认上传目标。")
        }

        do {
            _ = try MacIntegrationTools.interpretShortcutTestResult(
                shortcutName: "通过 uPic 上传",
                exitCode: 0,
                stderr: "",
                probeOutcome: nil
            )
            Issue.record("Expected error when shortcut did not trigger uPic")
        } catch {
            #expect(error.localizedDescription.contains("通过 uPic 上传"))
        }

        do {
            _ = try MacIntegrationTools.interpretShortcutTestResult(
                shortcutName: "Upload with uPic",
                exitCode: 1,
                stderr: "Error: access denied\n",
                probeOutcome: nil
            )
            Issue.record("Expected stderr error")
        } catch {
            #expect(error.localizedDescription.contains("access denied"))
        }

        do {
            _ = try MacIntegrationTools.interpretShortcutTestResult(
                shortcutName: "Upload with uPic",
                exitCode: 127,
                stderr: "",
                probeOutcome: nil
            )
            Issue.record("Expected exit code error")
        } catch {
            #expect(error.localizedDescription.contains("127"))
        }
    }

    @Test func runShortcutTestUploadVerifiesShortcutPassesPNGWithoutOutputFlagAndCleansUp() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacIntShortcutOK-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let receivedPath = tempDir.appendingPathComponent("received_path.txt")
        let receivedArgs = tempDir.appendingPathComponent("received_args.txt")
        let mockShortcuts = tempDir.appendingPathComponent("shortcuts")
        let scriptContent = """
        #!/usr/bin/env bash
        set -euo pipefail
        if [[ "${1:-}" == "list" ]]; then
          printf 'Other Shortcut\\n通过 uPic 上传\\n'
          exit 0
        fi
        printf '%s\\n' "$@" > '\(receivedArgs.path)'
        [[ "${1:-}" == "run" && "${2:-}" == "通过 uPic 上传" && "${3:-}" == "-i" ]] || { echo "unexpected args: $*" >&2; exit 2; }
        [[ $# -eq 4 ]] || { echo "unexpected extra args: $*" >&2; exit 3; }
        printf '%s' "$4" > '\(receivedPath.path)'
        [[ -f "$4" && -s "$4" ]] || { echo "missing file" >&2; exit 4; }
        header="$(od -An -tx1 -N8 "$4" | tr -d ' \\n')"
        [[ "$header" == "89504e470d0a1a0a" ]] || { echo "not png: $header" >&2; exit 5; }
        sleep 0.25
        """
        try scriptContent.write(to: mockShortcuts, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockShortcuts.path)

        let probe = MacShortcutTestProbe()
        let expectedOutcome = DestinationTestOutcome(
            uploadedURL: "https://cdn.example.invalid/integration-ok.png",
            displayURL: "https://cdn.example.invalid/integration-ok.png",
            remoteID: "remote-1",
            objectKey: "integration-ok.png",
            cleanup: .cleanedUp
        )

        let simulateIntentTask = Task {
            for _ in 0..<40 {
                if let path = try? String(contentsOf: receivedPath, encoding: .utf8), !path.isEmpty {
                    let filename = URL(fileURLWithPath: path).lastPathComponent
                    if let token = probe.claimIfMatching(
                        filename: filename,
                        sha256: DestinationTestUploader.samplePNGSHA256
                    ) {
                        probe.recordSuccess(token, outcome: expectedOutcome)
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }

        let outcome = try await MacIntegrationTools.runShortcutTestUpload(
            locale: Locale(identifier: "zh-Hans"),
            shortcutsPath: mockShortcuts.path,
            probe: probe
        )
        await simulateIntentTask.value

        #expect(outcome == expectedOutcome)
        let args = try String(contentsOf: receivedArgs, encoding: .utf8)
        #expect(!args.contains("-o"))
        #expect(!args.contains("--output-type"))

        let tempFilePath = try String(contentsOf: receivedPath, encoding: .utf8)
        #expect(tempFilePath.hasSuffix(".png"))
        #expect(!FileManager.default.fileExists(atPath: tempFilePath))
        let parentDir = URL(fileURLWithPath: tempFilePath).deletingLastPathComponent().path
        #expect(!FileManager.default.fileExists(atPath: parentDir))
    }

    @Test func runShortcutTestUploadFailsFastWhenShortcutNotInstalled() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacIntMissing-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let runMarker = tempDir.appendingPathComponent("ran.txt")
        let mockShortcuts = tempDir.appendingPathComponent("shortcuts")
        let scriptContent = """
        #!/usr/bin/env bash
        if [[ "${1:-}" == "list" ]]; then
          printf 'Unrelated Shortcut\\n'
          exit 0
        fi
        echo "should-not-run" > '\(runMarker.path)'
        exit 99
        """
        try scriptContent.write(to: mockShortcuts, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockShortcuts.path)

        do {
            _ = try await MacIntegrationTools.runShortcutTestUpload(
                locale: Locale(identifier: "zh-Hans"),
                shortcutsPath: mockShortcuts.path,
                probe: MacShortcutTestProbe()
            )
            Issue.record("Expected missing shortcut failure")
        } catch {
            #expect(error.localizedDescription.contains("通过 uPic 上传"))
        }
        #expect(!FileManager.default.fileExists(atPath: runMarker.path))
    }

    @Test func runShortcutTestUploadCancellationTerminatesProcessAndCleansUp() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacIntCancel-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let marker = tempDir.appendingPathComponent("received_path.txt")
        let mockShortcuts = tempDir.appendingPathComponent("shortcuts")
        let scriptContent = """
        #!/usr/bin/env bash
        if [[ "${1:-}" == "list" ]]; then
          printf 'Upload with uPic\\n'
          exit 0
        fi
        printf '%s' "$4" > '\(marker.path)'
        exec sleep 30
        """
        try scriptContent.write(to: mockShortcuts, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockShortcuts.path)

        let probe = MacShortcutTestProbe()
        let started = ContinuousClock.now
        let task = Task {
            try await MacIntegrationTools.runShortcutTestUpload(
                locale: Locale(identifier: "en-US"),
                shortcutsPath: mockShortcuts.path,
                probe: probe
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(ContinuousClock.now - started < .seconds(3))
        if let tempFilePath = try? String(contentsOf: marker, encoding: .utf8), !tempFilePath.isEmpty {
            #expect(!FileManager.default.fileExists(atPath: tempFilePath))
            #expect(!probe.mightMatch(filename: URL(fileURLWithPath: tempFilePath).lastPathComponent))
        }
    }
}
#endif
