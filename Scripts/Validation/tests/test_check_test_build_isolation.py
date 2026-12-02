"""Regression tests for Xcode's package configuration boundary, without Xcode."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_test_build_isolation import IsolationError, check_lines


def build_log(configuration="Debug-UITesting", flags="-Onone -DDEBUG"):
    # Command shapes match Xcode's real SwiftDriver, requirements and compilation
    # records; only paths and unrelated compiler arguments are removed.
    result = ["Command line invocation:", f" /Xcode/usr/bin/xcodebuild build-for-testing -configuration {configuration}"]
    for header, wrapper in [
        ("", "builtin-SwiftDriver"),
        (" Compilation Requirements", "builtin-Swift-Compilation-Requirements"),
        (" Compilation", "builtin-Swift-Compilation"),
    ]:
        result += [
            f"SwiftDriver{header} UPicUI normal arm64 com.apple.xcode.tools.swift.compiler (in target 'UPicUI' from project 'UPicKit')",
            f" {wrapper} -- /Xcode/usr/bin/swiftc -module-name UPicUI {flags} @/build/UPicKit.build/{configuration}/UPicUI-t.build/Objects-normal/arm64/UPicUI.SwiftFileList",
        ]
    return result + [
        "SwiftCompile normal arm64 /source/UPicKit/Sources/UPicUI/AppModel.swift (in target 'UPicUI' from project 'UPicKit')",
        "** TEST BUILD SUCCEEDED **",
    ]


class IsolationTests(unittest.TestCase):
    def test_real_command_shapes_for_both_custom_configurations(self):
        for configuration in ("Debug-UITesting", "Debug-ShareTesting", "Debug"):
            with self.subTest(configuration=configuration):
                self.assertEqual(check_lines(build_log(configuration)).compiler_commands, 3)

    def test_old_configuration_and_release_are_rejected_even_with_debug_flags(self):
        for configuration in ("UITesting", "ShareTesting", "Release"):
            with self.subTest(configuration=configuration), self.assertRaises(IsolationError):
                check_lines(build_log(configuration))

    def test_one_bad_command_cannot_hide_between_good_commands(self):
        lines = build_log()
        lines[5] = lines[5].replace("-Onone -DDEBUG", "-O")
        with self.assertRaisesRegex(IsolationError, "缺少 Swift -DDEBUG"):
            check_lines(lines)

    def test_clang_debug_macro_is_not_swift_conditional_compilation(self):
        with self.assertRaisesRegex(IsolationError, "缺少 Swift -DDEBUG"):
            check_lines(build_log(flags="-Onone -Xcc -DDEBUG"))
        self.assertEqual(check_lines(build_log(flags="-Onone -D DEBUG -Xcc -DDEBUG=1")).compiler_commands, 3)

    def test_optimized_override_is_rejected(self):
        for flags in ("-DDEBUG", "-DDEBUG -Onone -O", "-DDEBUG -Osize"):
            with self.subTest(flags=flags), self.assertRaisesRegex(IsolationError, "-Onone"):
                check_lines(build_log(flags=flags))

    def test_incremental_app_or_other_target_compile_is_not_appmodel_evidence(self):
        for replacement in ("", "SwiftCompile normal arm64 AppModel.swift (in target 'uPic-macOS' from project 'uPic')"):
            lines = build_log()
            lines[-2] = replacement
            with self.assertRaisesRegex(IsolationError, "AppModel.swift 实际编译"):
                check_lines(lines)

    def test_release_package_mapping_is_rejected_even_when_app_is_debug(self):
        lines = [line.replace("UPicKit.build/Debug-UITesting/", "UPicKit.build/Release/") for line in build_log()]
        with self.assertRaisesRegex(IsolationError, "实际构建路径不是 Debug"):
            check_lines(lines)

    def test_partial_empty_and_failed_logs_cannot_pass(self):
        for lines in ([], build_log()[:-1], build_log() + ["** TEST BUILD FAILED **"],
                      [line for line in build_log() if "builtin-SwiftDriver" not in line]):
            with self.subTest(lines=len(lines)), self.assertRaises(IsolationError):
                check_lines(lines)

    def test_cli_redacts_input_and_reports_line_number(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "build.log"
            lines = build_log(flags="-O -DSYNTHETIC_SECRET_DO_NOT_PRINT")
            log.write_text("\n".join(lines))
            script = Path(__file__).resolve().parents[1] / "check_test_build_isolation.py"
            result = subprocess.run([sys.executable, str(script), str(log)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("第 4 行", result.stderr)
            self.assertNotIn("SYNTHETIC_SECRET", result.stderr + result.stdout)
            self.assertNotIn(directory, result.stderr + result.stdout)


if __name__ == "__main__":
    unittest.main()
