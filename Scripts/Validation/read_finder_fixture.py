#!/usr/bin/env python3
"""Read only a UUID-scoped Finder manual acceptance fixture; never open live data."""
import hashlib
import json
import os
import pathlib
import pwd
import sqlite3
import sys
import uuid


def inspect(directory: str) -> dict:
    root = pathlib.Path(directory).resolve(strict=True)
    fixtures = (pathlib.Path(pwd.getpwuid(os.getuid()).pw_dir)
                / "Library/Application Support/uPic-UI-Fixtures").resolve(strict=True)
    if root.parent != fixtures or not root.name.startswith("FinderManual-20261003-"):
        raise ValueError("Only this task's isolated Finder manual fixtures may be read.")
    uuid.UUID(root.name.removeprefix("FinderManual-20261003-"))
    identity = json.loads((root / "finder-manual-fixture.json").read_text())
    if identity["directory"] != str(root) or identity["pluginID"] != "test.upic.finder-menu":
        raise ValueError("Fixture identity does not match.")
    selection = json.loads((root / "NativeLibrary.json").read_text())
    partition = str(selection["active"])
    uuid.UUID(partition)
    active = root / "NativeLibraries" / partition
    jobs = []
    with sqlite3.connect((active / "Local.sqlite").as_uri() + "?mode=ro", uri=True) as db:
        db.execute("PRAGMA query_only = ON")
        for (payload,) in db.execute("SELECT ZVALUE FROM ZNATIVEJOB WHERE ZVALUE IS NOT NULL"):
            value = json.loads(payload)
            job = {key: value.get(key) for key in ["id", "batchID", "position", "filename", "state",
                   "errorMessage", "stagedFileName", "objectKey"]}
            job["destinationID"] = value.get("destination", {}).get("id")
            job["destinationName"] = value.get("destination", {}).get("name")
            jobs.append(job)
    with sqlite3.connect((active / "Library.sqlite").as_uri() + "?mode=ro", uri=True) as db:
        db.execute("PRAGMA query_only = ON")
        records = db.execute("SELECT COUNT(*) FROM ZNATIVERECORD").fetchone()[0]
    staged = []
    for file in sorted((root / "Staging").iterdir()):
        if file.is_file() and not file.is_symlink():
            data = file.read_bytes()
            staged.append({"name": file.name, "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
    return {"directory": str(root), "defaultID": identity["defaultID"], "selectedID": identity["selectedID"],
            "jobs": jobs, "recordCount": records, "staging": staged}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: read_finder_fixture.py <isolated FinderManual-20261003-UUID directory>")
    print(json.dumps(inspect(sys.argv[1]), ensure_ascii=False, indent=2))
