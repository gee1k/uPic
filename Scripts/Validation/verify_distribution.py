#!/usr/bin/env python3
"""Verify exported uPic App Store packages without installing or uploading them.

Example:
  python3 Scripts/Validation/verify_distribution.py --mac-package /path/uPic.pkg \
      --ios-package /path/uPic.ipa --expected-build 117 --output /path/report.json

Run with access to the system certificate trust service. Package payloads and
profile decoding stay in a private temporary directory or process memory. The
report contains selected public identifiers and checks, never full profiles.
"""

import argparse
import datetime
import fnmatch
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile


TEAM = "W863J6W8DZ"
APP_GROUP = "group.svend.uPic"
CLOUD_CONTAINER = "iCloud.com.svend.uPic.ios"
EXPECTED = {
    "com.svend.uPic.macos": ("macOS", True, True),
    "com.svend.uPic.macos.uPicShareExtension": ("macOS", True, False),
    "com.svend.uPic.macos.FinderExtension": ("macOS", False, False),
    "com.svend.uPic.ios": ("iOS", True, True),
    "com.svend.uPic.ios.share": ("iOS", True, True),
    "com.svend.uPic.ios.widgets": ("iOS", False, False),
}


def run(*args):
    """Capture diagnostics instead of exposing package/profile contents."""
    return subprocess.run([str(arg) for arg in args], capture_output=True, timeout=120)


def checked(*args):
    result = run(*args)
    if result.returncode:
        raise RuntimeError(f"{Path(str(args[0])).name} operation failed ({result.returncode})")
    return result.stdout


def parse_entitlements(raw):
    """Parse XML, binary plist, or codesign's effective DER rendering.

    Modern signatures can carry DER-only entitlements. The deprecated :- XML
    extraction can warn about a missing XML blob despite valid DER data. The
    default renderer reads the effective DER data; reject unknown types instead
    of silently treating an unreadable entitlement as false.
    """
    if raw.lstrip().startswith(b"<?xml") or raw.startswith(b"bplist"):
        value = plistlib.loads(raw)
        if not isinstance(value, dict):
            raise RuntimeError("Expected an entitlement dictionary")
        return value
    lines = [(len(line) - len(line.lstrip("\t")), line.lstrip("\t"))
             for line in raw.decode().splitlines() if line.strip()]

    def parse_value(index):
        depth, line = lines[index]
        if line == "[Dict]":
            value, index = {}, index + 1
            while index < len(lines) and lines[index][0] > depth:
                key_depth, key = lines[index]
                if key_depth != depth + 1 or not key.startswith("[Key] "):
                    raise RuntimeError("Unexpected entitlement dictionary renderer")
                if index + 1 >= len(lines) or lines[index + 1] != (depth + 1, "[Value]"):
                    raise RuntimeError("Missing entitlement value marker")
                if index + 2 >= len(lines):
                    raise RuntimeError("Missing entitlement value")
                item, index = parse_value(index + 2)
                value[key.removeprefix("[Key] ")] = item
            return value, index
        if line == "[Array]":
            value, index = [], index + 1
            while index < len(lines) and lines[index][0] > depth:
                item, index = parse_value(index)
                value.append(item)
            return value, index
        if line.startswith("[String] "):
            return line.removeprefix("[String] "), index + 1
        if line in ("[Bool] true", "[Bool] false"):
            return line == "[Bool] true", index + 1
        if line.startswith("[Integer] "):
            return int(line.removeprefix("[Integer] ")), index + 1
        raise RuntimeError("Unsupported entitlement renderer type")

    if not lines:
        raise RuntimeError("Missing effective signed entitlements")
    result, end = parse_value(0)
    if end != len(lines) or not isinstance(result, dict):
        raise RuntimeError("Incomplete signed entitlement dictionary")
    return result


def signed_entitlements(bundle):
    """Read the current effective signature, including DER-only entitlements."""
    return parse_entitlements(checked("/usr/bin/codesign", "-d", "--entitlements", "-", bundle))


def info_plist(bundle):
    path = bundle / "Contents/Info.plist" if (bundle / "Contents").is_dir() else bundle / "Info.plist"
    return plistlib.loads(path.read_bytes())


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def profile_authorizes(value, allowlist):
    """Match Apple's profile allowlist, which may be a string or string array.

    Profiles authorize a set, not a textually identical entitlement dictionary;
    wildcard allowances are documented in Apple's TN3125.
    """
    values = [allowlist] if isinstance(allowlist, str) else allowlist
    return isinstance(values, list) and any(
        isinstance(pattern, str) and fnmatch.fnmatchcase(value, pattern)
        for pattern in values
    )


def inspect_bundle(bundle, expected_build):
    info = info_plist(bundle)
    bundle_id = info["CFBundleIdentifier"]
    if bundle_id not in EXPECTED:
        raise RuntimeError(f"Unexpected distribution bundle: {bundle_id}")
    platform, uses_cloud, uses_push = EXPECTED[bundle_id]
    entitlements = signed_entitlements(bundle)
    signature = run("/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures", "--verbose=2", bundle)
    trust_failure = b"CSSMERR_TP_NOT_TRUSTED" in signature.stderr
    profile_path = bundle / ("Contents/embedded.provisionprofile" if platform == "macOS" else "embedded.mobileprovision")
    profile = plistlib.loads(checked("/usr/bin/security", "cms", "-D", "-i", profile_path))
    authorized = profile.get("Entitlements", {})
    group = entitlements.get("com.apple.security.application-groups", [])
    debug_keys = ("get-task-allow", "com.apple.security.get-task-allow")
    debug_disabled = all(not entitlements.get(key, False) and not authorized.get(key, False) for key in debug_keys)
    app_identifier = entitlements.get("application-identifier", entitlements.get("com.apple.application-identifier"))
    authorized_identifier = authorized.get("application-identifier", authorized.get("com.apple.application-identifier"))
    cloud_environment = entitlements.get("com.apple.developer.icloud-container-environment")
    push_environment = entitlements.get("aps-environment", entitlements.get("com.apple.developer.aps-environment"))
    expiration = profile.get("ExpirationDate")
    now = datetime.datetime.now(datetime.timezone.utc)
    profile_current = expiration is not None and expiration.replace(tzinfo=datetime.timezone.utc) > now
    distribution_profile = not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices", False)
    shared_keychain = info.get("UPicKeychainGroup")
    checks = {
        "strictSignature": signature.returncode == 0,
        "expectedBuild": str(info["CFBundleVersion"]) == expected_build,
        "expectedTeam": entitlements.get("com.apple.developer.team-identifier") == TEAM,
        "profileTeamAuthorized": (
            TEAM in profile.get("TeamIdentifier", [])
            and authorized.get("com.apple.developer.team-identifier") == TEAM
        ),
        "applicationIdentifierMatchesProfile": (
            isinstance(app_identifier, str) and app_identifier == authorized_identifier
            and any(app_identifier == f"{prefix}.{bundle_id}" for prefix in profile.get("ApplicationIdentifierPrefix", []))
        ),
        "appGroup": APP_GROUP in group and APP_GROUP in authorized.get("com.apple.security.application-groups", []),
        "debuggingDisabled": debug_disabled,
        "distributionProfile": distribution_profile,
        "profileCurrent": profile_current,
        "noSandboxExceptions": not any(key.startswith("com.apple.security.temporary-exception") for key in entitlements),
    }
    if bundle_id == "com.svend.uPic.ios.widgets":
        checks["widgetExtension"] = (
            info.get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.widgetkit-extension"
        )
    if platform == "macOS":
        checks["appSandbox"] = entitlements.get("com.apple.security.app-sandbox") is True
        if bundle_id.endswith("FinderExtension"):
            checks["finderUIElement"] = info.get("LSUIElement") is True
        checks["userSelectedFileAccess"] = any(
            entitlements.get(key) is True for key in (
                "com.apple.security.files.user-selected.read-only",
                "com.apple.security.files.user-selected.read-write",
            )
        )
        if bundle_id.endswith("FinderExtension") or bundle_id == "com.svend.uPic.macos":
            checks["appScopedBookmarks"] = entitlements.get("com.apple.security.files.bookmarks.app-scope") is True
        if uses_cloud:
            checks["networkClient"] = entitlements.get("com.apple.security.network.client") is True
    if uses_cloud:
        checks["sharedKeychainConfigured"] = (
            isinstance(shared_keychain, str) and "$(" not in shared_keychain
            and shared_keychain.endswith(".com.svend.uPic.shared")
            and shared_keychain in entitlements.get("keychain-access-groups", [])
        )
        checks["sharedKeychainAuthorized"] = (
            isinstance(shared_keychain, str)
            and profile_authorizes(shared_keychain, authorized.get("keychain-access-groups"))
        )
        checks["productionCloudKit"] = (
            cloud_environment == "Production"
            and profile_authorizes("Production", authorized.get("com.apple.developer.icloud-container-environment"))
            and CLOUD_CONTAINER in entitlements.get("com.apple.developer.icloud-container-identifiers", [])
            and CLOUD_CONTAINER in authorized.get("com.apple.developer.icloud-container-identifiers", [])
            and "CloudKit" in entitlements.get("com.apple.developer.icloud-services", [])
            and profile_authorizes("CloudKit", authorized.get("com.apple.developer.icloud-services"))
        )
    if uses_push:
        checks["productionAPNs"] = (
            push_environment == "production"
            and authorized.get("aps-environment", authorized.get("com.apple.developer.aps-environment")) == "production"
        )
    fixture_count = sum(path.suffix.lower() == ".storekit" for path in bundle.rglob("*"))
    xctest_count = sum(path.suffix.lower() == ".xctest" for path in bundle.rglob("*"))
    checks["noStoreKitFixtures"] = fixture_count == 0
    checks["noXCTestBundles"] = xctest_count == 0
    executable = bundle / ("Contents/MacOS" if platform == "macOS" else "") / info["CFBundleExecutable"]
    architectures = checked("/usr/bin/lipo", "-archs", executable).decode().split()
    if platform == "macOS":
        checks["universal"] = set(architectures) == {"arm64", "x86_64"}
        architecture_entitlements = [
            checked("/usr/bin/codesign", "-d", "--architecture", architecture, "--entitlements", "-", bundle)
            for architecture in architectures
        ]
        checks["entitlementsMatchAcrossArchitectures"] = all(value == architecture_entitlements[0] for value in architecture_entitlements)
    return {
        "bundle": bundle_id,
        "platform": platform,
        "version": info["CFBundleShortVersionString"],
        "build": str(info["CFBundleVersion"]),
        "LSUIElement": info.get("LSUIElement") if platform == "macOS" else "not-required",
        "architectures": architectures,
        "cloudKitEnvironment": cloud_environment if uses_cloud else "not-required",
        "apnsEnvironment": push_environment if uses_push else "not-required",
        "getTaskAllow": any(bool(entitlements.get(key, False)) for key in debug_keys),
        "sharedKeychainGroup": shared_keychain if uses_cloud else "not-required",
        "testFixtures": fixture_count,
        "xctest": xctest_count,
        "certificateTrustUnavailable": trust_failure,
        "checks": checks,
        "passed": all(checks.values()),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mac-package", type=Path)
    parser.add_argument("--ios-package", type=Path)
    parser.add_argument("--expected-build", required=True)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--historical-report", type=Path)
    args = parser.parse_args()
    if args.mac_package is None and args.ios_package is None:
        parser.error("Provide at least one exported package")
    mac_package = args.mac_package.resolve() if args.mac_package else None
    ios_package = args.ios_package.resolve() if args.ios_package else None
    platforms = [platform for platform, package in [("macOS", mac_package), ("iOS", ios_package)] if package]
    report = {
        "verifiedAtUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "verificationScope": "Exported packages only; no installation, purchase, upload or App Store review",
        "expectedBuild": args.expected_build,
        "providedPlatforms": platforms,
        "completeTwoPlatformDistribution": len(platforms) == 2,
        "packageSHA256": {platform: sha256(package) for platform, package in [("macOS", mac_package), ("iOS", ios_package)] if package},
        "historicalReport": str(args.historical_report) if args.historical_report else None,
        "historicalReportSHA256": sha256(args.historical_report) if args.historical_report else None,
        "historicalFailureContext": (
            "The earlier archive report is preserved unchanged. Its strictSignature=false checks ran "
            "without certificate trust-service access (CSSMERR_TP_NOT_TRUSTED); this exported-package "
            "recheck uses the system trust service. These are different package stages."
            if args.historical_report else None
        ),
    }
    with tempfile.TemporaryDirectory(prefix="upic-distribution-", dir="/private/tmp") as directory:
        root = Path(directory)
        mac_root, ios_root = root / "mac", root / "ios"
        installer_passed = True
        if mac_package:
            checked("/usr/sbin/pkgutil", "--expand-full", mac_package, mac_root)
            package_signature = run("/usr/sbin/pkgutil", "--check-signature", mac_package)
            report["macInstallerSignature"] = package_signature.returncode == 0
            report["macInstallerDistributionIdentity"] = b"3rd Party Mac Developer Installer:" in package_signature.stdout
            installer_passed = report["macInstallerSignature"] and report["macInstallerDistributionIdentity"]
        if ios_package:
            checked("/usr/bin/ditto", "-x", "-k", ios_package, ios_root)
        apps = list(mac_root.rglob("*.app")) + list((ios_root / "Payload").glob("*.app"))
        bundles = [bundle for app in apps for bundle in [app, *app.rglob("*.appex")]]
        report["bundles"] = [inspect_bundle(bundle, args.expected_build) for bundle in bundles]
        seen = [entry["bundle"] for entry in report["bundles"]]
        report["allExpectedBundles"] = len(seen) == len(EXPECTED) and set(seen) == set(EXPECTED)
        expected_provided = {identifier for identifier, (platform, _, _) in EXPECTED.items() if platform in platforms}
        report["expectedProvidedBundles"] = len(seen) == len(expected_provided) and set(seen) == expected_provided
        shared_groups = [entry["sharedKeychainGroup"] for entry in report["bundles"]
                         if EXPECTED[entry["bundle"]][1]]
        report["sharedKeychainMatchesAcrossProvidedAppsAndExtensions"] = len(shared_groups) == 2 * len(platforms) and len(set(shared_groups)) == 1
        report["passed"] = (
            report["expectedProvidedBundles"] and installer_passed
            and report["sharedKeychainMatchesAcrossProvidedAppsAndExtensions"]
            and all(entry["passed"] for entry in report["bundles"])
        )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps({"passed": report["passed"], "build": args.expected_build, "bundles": len(report["bundles"]), "report": str(args.output)}))
    raise SystemExit(0 if report["passed"] else 1)


if __name__ == "__main__":
    main()
