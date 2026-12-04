#!/usr/bin/env python3
"""Generate and Apple-sign the bundled macOS Shortcuts for uPic Integrations.

Run on a macOS machine signed into iCloud whenever the UploadToUPic AppIntent
signature changes:

    python3 Scripts/generate-shortcuts.py
"""
from __future__ import annotations

import plistlib
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT_DIR = ROOT / "Config" / "Shortcuts"

SHORTCUT_SPECS = [
    (
        "Upload with uPic",
        "8F0C4E12-7A4D-4D62-9B4C-2B6E4F7D9A01",
        "8F0C4E12-7A4D-4D62-9B4C-2B6E4F7D9B01",
    ),
    (
        "通过 uPic 上传",
        "8F0C4E12-7A4D-4D62-9B4C-2B6E4F7D9A02",
        "8F0C4E12-7A4D-4D62-9B4C-2B6E4F7D9B02",
    ),
]


def build_shortcut_plist(action_uuid: str, combine_uuid: str) -> bytes:
    shortcut = {
        "WFWorkflowClientVersion": "3607.0.2",
        "WFWorkflowMinimumClientVersion": 1113,
        "WFWorkflowMinimumClientVersionString": "1113",
        "WFWorkflowHasOutputFallback": False,
        "WFWorkflowHasShortcutInputVariables": True,
        "WFWorkflowIcon": {
            "WFWorkflowIconStartColor": 463140863,  # Blue
            "WFWorkflowIconGlyphNumber": 59761,     # Cloud upload
        },
        "WFWorkflowImportQuestions": [],
        "WFWorkflowInputContentItemClasses": [
            "WFGenericFileContentItem",
            "WFImageContentItem",
            "WFAVAssetContentItem",
            "WFPDFContentItem",
        ],
        "WFWorkflowNoInputBehavior": {
            "Name": "WFWorkflowNoInputBehaviorAskForInput",
            "Parameters": {
                "ItemClass": "WFGenericFileContentItem",
            },
        },
        "WFWorkflowOutputContentItemClasses": [
            "WFStringContentItem",
        ],
        "WFWorkflowTypes": [
            "NCWidget",
            "WatchKit",
            "QuickActions",
        ],
        "WFWorkflowActions": [
            {
                "WFWorkflowActionIdentifier": "com.svend.uPic.macos.UploadToUPic",
                "WFWorkflowActionParameters": {
                    "AppIntentDescriptor": {
                        "ActionRequiresAppInstallation": True,
                        "AppIntentIdentifier": "UploadToUPic",
                        "BundleIdentifier": "com.svend.uPic.macos",
                        "Name": "uPic",
                        "TeamIdentifier": "W863J6W8DZ",
                    },
                    "ShowWhenRun": False,
                    "UUID": action_uuid,
                    "files": {
                        "Value": {
                            "Type": "ExtensionInput",
                        },
                        "WFSerializationType": "WFTextTokenAttachment",
                    },
                    "outputFormat": "url",
                },
            },
            {
                "WFWorkflowActionIdentifier": "is.workflow.actions.text.combine",
                "WFWorkflowActionParameters": {
                    "UUID": combine_uuid,
                    "WFTextSeparator": "New Lines",
                    "text": {
                        "Value": {
                            "OutputName": "Uploaded Links",
                            "OutputUUID": action_uuid,
                            "Type": "ActionOutput",
                        },
                        "WFSerializationType": "WFTextTokenAttachment",
                    },
                },
            },
            {
                "WFWorkflowActionIdentifier": "is.workflow.actions.output",
                "WFWorkflowActionParameters": {
                    "WFOutput": {
                        "Value": {
                            "attachmentsByRange": {
                                "{0, 1}": {
                                    "OutputName": "Combined Text",
                                    "OutputUUID": combine_uuid,
                                    "Type": "ActionOutput",
                                },
                            },
                            "string": "\ufffc",
                        },
                        "WFSerializationType": "WFTextTokenString",
                    },
                },
            },
        ],
    }
    return plistlib.dumps(shortcut, fmt=plistlib.FMT_BINARY)


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        for name, action_uuid, combine_uuid in SHORTCUT_SPECS:
            raw_path = tmp_dir / f"{name}.raw.shortcut"
            out_path = OUT_DIR / f"{name}.shortcut"
            raw_path.write_bytes(build_shortcut_plist(action_uuid, combine_uuid))
            subprocess.run(
                [
                    "shortcuts",
                    "sign",
                    "--mode",
                    "anyone",
                    "--input",
                    str(raw_path),
                    "--output",
                    str(out_path),
                ],
                check=True,
            )
            out_path.chmod(0o644)
            head = out_path.read_bytes()[:4]
            if head != b"AEA1":
                raise RuntimeError(f"Expected signed AEA1 archive for {out_path}, got {head!r}")
            print(f"Signed {out_path.relative_to(ROOT)} ({out_path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
