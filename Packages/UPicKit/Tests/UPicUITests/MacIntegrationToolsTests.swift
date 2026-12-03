#if os(macOS)
import Foundation
import Testing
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

    @Test func exportedScriptSwitchesDefaultOutputModeForObsidian() {
        let sample = """
        #!/usr/bin/env bash
        OUTPUT_MODE="raw"        # raw | keep | upic
        """
        #expect(MacIntegrationTools.exportedScriptContent(from: sample, mode: .standard) == sample)
        let obsidian = MacIntegrationTools.exportedScriptContent(from: sample, mode: .obsidianUPic)
        #expect(obsidian.contains("OUTPUT_MODE=\"upic\""))
        #expect(!obsidian.contains("OUTPUT_MODE=\"raw\""))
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
}
#endif
