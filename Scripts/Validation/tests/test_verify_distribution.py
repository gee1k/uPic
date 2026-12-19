"""Distribution checks must reject unauthorized groups despite valid signatures."""

from datetime import datetime, timedelta, timezone
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify_distribution as verification


class EntitlementParsingTests(unittest.TestCase):
    def test_effective_der_renderer_handles_nested_values(self):
        raw = (
            "[Dict]\n"
            "\t[Key] com.apple.security.application-groups\n\t[Value]\n\t\t[Array]\n"
            "\t\t\t[String] group.svend.uPic\n"
            "\t[Key] com.apple.security.app-sandbox\n\t[Value]\n\t\t[Bool] true\n"
            "\t[Key] get-task-allow\n\t[Value]\n\t\t[Bool] false\n"
            "\t[Key] example-limit\n\t[Value]\n\t\t[Integer] 100\n"
        ).encode()
        self.assertEqual(verification.parse_entitlements(raw), {
            "com.apple.security.application-groups": ["group.svend.uPic"],
            "com.apple.security.app-sandbox": True,
            "get-task-allow": False,
            "example-limit": 100,
        })

    def test_xml_and_binary_signatures_preserve_effective_values(self):
        expected = {"keychain-access-groups": ["W863J6W8DZ.com.svend.uPic.shared"], "get-task-allow": False}
        for format_ in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            with self.subTest(format=format_):
                self.assertEqual(verification.parse_entitlements(plistlib.dumps(expected, fmt=format_)), expected)

    def test_partial_unknown_or_multiple_roots_fail_closed(self):
        malformed = (
            b"", b"[Dict]\n\t[Key] missing",
            b"[Dict]\n\t[Key] missing\n\t[Value]",
            b"[Dict]\n\t[Key] unsafe\n\t[Value]\n\t\t[Unknown] enabled",
            b"[Dict]\n[String] extra-root",
            plistlib.dumps(["not-a-dictionary"]),
        )
        for raw in malformed:
            with self.subTest(raw=raw), self.assertRaises(RuntimeError):
                verification.parse_entitlements(raw)


class ProfileAuthorizationTests(unittest.TestCase):
    def test_widget_requires_widgetkit_and_authorized_group_without_cloud_or_push(self):
        identifier = "com.svend.uPic.ios.widgets"
        entitlements = {
            "application-identifier": f"{verification.TEAM}.{identifier}",
            "com.apple.developer.team-identifier": verification.TEAM,
            "com.apple.security.application-groups": [verification.APP_GROUP],
        }
        profile = {
            "ApplicationIdentifierPrefix": [verification.TEAM],
            "TeamIdentifier": [verification.TEAM],
            "ExpirationDate": datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(days=1),
            "Entitlements": dict(entitlements),
        }
        info = {
            "CFBundleIdentifier": identifier, "CFBundleVersion": "142",
            "CFBundleShortVersionString": "2.1.3", "CFBundleExecutable": "Widgets",
            "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
        }

        def checked(*args):
            if args[:2] == ("/usr/bin/security", "cms"):
                return plistlib.dumps(profile)
            if args[:2] == ("/usr/bin/lipo", "-archs"):
                return b"arm64\n"
            self.fail("Unexpected external command")

        bundle = Path("Widgets.appex")
        with patch.object(verification, "info_plist", return_value=info), \
             patch.object(verification, "signed_entitlements", return_value=entitlements), \
             patch.object(verification, "checked", side_effect=checked), \
             patch.object(verification, "run", return_value=subprocess.CompletedProcess([], 0, b"", b"")):
            widget = verification.inspect_bundle(bundle, "142")
            self.assertTrue(widget["passed"])
            self.assertEqual(widget["platform"], "iOS")
            self.assertEqual(widget["sharedKeychainGroup"], "not-required")
            self.assertFalse(verification.inspect_bundle(bundle, "143")["passed"])
            with patch.dict(info, NSExtension={"NSExtensionPointIdentifier": "com.apple.share-services"}):
                self.assertFalse(verification.inspect_bundle(bundle, "142")["passed"])
            profile["Entitlements"].pop("com.apple.security.application-groups")
            self.assertFalse(verification.inspect_bundle(bundle, "142")["passed"])
            info["CFBundleIdentifier"] = "com.svend.uPic.ios.unexpected"
            with self.assertRaisesRegex(RuntimeError, "Unexpected distribution bundle"):
                verification.inspect_bundle(bundle, "142")

    def test_apple_allowlists_can_authorize_production_without_textual_equality(self):
        self.assertTrue(verification.profile_authorizes("Production", ["Development", "Production"]))
        self.assertTrue(verification.profile_authorizes("CloudKit", "*"))
        self.assertTrue(verification.profile_authorizes("W863J6W8DZ.com.svend.uPic.shared", ["W863J6W8DZ.*"]))
        self.assertFalse(verification.profile_authorizes("OTHER.com.svend.uPic.shared", ["W863J6W8DZ.*"]))
        self.assertFalse(verification.profile_authorizes("Production", ["Development"]))

    def test_missing_or_wrong_type_allowlists_do_not_authorize(self):
        for allowlist in (None, True, 100, [], [None, 100], {"Production": True}):
            with self.subTest(allowlist=allowlist):
                self.assertFalse(verification.profile_authorizes("Production", allowlist))

    def test_valid_signature_and_sandbox_cannot_hide_missing_group_or_wrong_team(self):
        identifier = "com.svend.uPic.macos.FinderExtension"
        app_identifier = f"{verification.TEAM}.{identifier}"
        entitlements = {
            "com.apple.application-identifier": app_identifier,
            "com.apple.developer.team-identifier": verification.TEAM,
            "com.apple.security.application-groups": [verification.APP_GROUP],
            "com.apple.security.app-sandbox": True,
            "com.apple.security.files.user-selected.read-only": True,
            "com.apple.security.files.bookmarks.app-scope": True,
        }
        profile = {
            "ApplicationIdentifierPrefix": [verification.TEAM],
            "TeamIdentifier": [verification.TEAM],
            "ExpirationDate": datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(days=1),
            "Entitlements": dict(entitlements),
        }
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory) / "Finder.appex"
            (bundle / "Contents").mkdir(parents=True)
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": identifier, "CFBundleVersion": "117",
                "CFBundleShortVersionString": "2.0.0", "CFBundleExecutable": "Finder",
                "LSUIElement": True,
            }))

            def checked(*args):
                if args[:2] == ("/usr/bin/security", "cms"):
                    return plistlib.dumps(profile)
                if args[:2] == ("/usr/bin/lipo", "-archs"):
                    return b"arm64 x86_64\n"
                if args[0] == "/usr/bin/codesign":
                    return plistlib.dumps(entitlements)
                self.fail("Unexpected external command")

            with patch.object(verification, "signed_entitlements", return_value=entitlements), \
                 patch.object(verification, "checked", side_effect=checked), \
                 patch.object(verification, "run", return_value=subprocess.CompletedProcess([], 0, b"", b"")):
                self.assertTrue(verification.inspect_bundle(bundle, "117")["passed"])
                info_path = bundle / "Contents/Info.plist"
                info = plistlib.loads(info_path.read_bytes())
                for missing_or_false in (None, False):
                    if missing_or_false is None:
                        info.pop("LSUIElement", None)
                    else:
                        info["LSUIElement"] = missing_or_false
                    info_path.write_bytes(plistlib.dumps(info))
                    invalid_finder = verification.inspect_bundle(bundle, "117")
                    self.assertTrue(invalid_finder["checks"]["strictSignature"])
                    self.assertFalse(invalid_finder["checks"]["finderUIElement"])
                    self.assertFalse(invalid_finder["passed"])
                info["LSUIElement"] = True
                info_path.write_bytes(plistlib.dumps(info))
                profile["Entitlements"].pop("com.apple.security.application-groups")
                missing_group = verification.inspect_bundle(bundle, "117")
                self.assertTrue(missing_group["checks"]["strictSignature"])
                self.assertTrue(missing_group["checks"]["appSandbox"])
                self.assertFalse(missing_group["checks"]["appGroup"])
                self.assertFalse(missing_group["passed"])
                profile["Entitlements"]["com.apple.security.application-groups"] = [verification.APP_GROUP]
                profile["TeamIdentifier"] = ["OTHERTEAM"]
                wrong_team = verification.inspect_bundle(bundle, "117")
                self.assertFalse(wrong_team["checks"]["profileTeamAuthorized"])
                self.assertFalse(wrong_team["passed"])


if __name__ == "__main__":
    unittest.main()
