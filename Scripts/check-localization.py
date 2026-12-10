#!/usr/bin/env python3
"""Check uPic's runtime localization keys and placeholder contracts.

Run from any directory. This reads production Swift and .strings files only;
no application, network, database, build, or test process is started.
--report-unlocalized lists review candidates, not automatic failures: enum raw
values and built-in metadata may be intentionally localized with L10n.text.
"""
from __future__ import annotations

import argparse
import json
import re
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG_ROOT = ROOT / "Packages/UPicKit/Sources/UPicLocalization/Resources"
HAN = re.compile(r"[\u3400-\u9fff]")
CALL = re.compile(r"L10n\.(tr|text)\(\s*$")


def decode_literal(value: str) -> str:
    # Generated .strings use JSON-compatible quote, slash and control escapes.
    # Swift also permits \u{...} in ordinary string literals.
    value = re.sub(r"\\u\{([0-9A-Fa-f]+)\}", lambda match: chr(int(match[1], 16)), value)
    return json.loads('"' + value + '"')


def string_at(source: str, start: int):
    """Scan an ordinary Swift string, respecting quoted nested expressions."""
    index = start + 1
    text = ""
    parts = []
    while index < len(source):
        char = source[index]
        if char == '"':
            parts.append(("text", text))
            return index + 1, parts
        if source.startswith("\\(", index):
            parts.append(("text", text))
            text = ""
            expression_start = index + 2
            index = expression_start
            depth = 1
            while index < len(source) and depth:
                if source[index] == '"':
                    index, _ = string_at(source, index)
                    continue
                if source[index] == "(":
                    depth += 1
                elif source[index] == ")":
                    depth -= 1
                index += 1
            if depth:
                raise ValueError("Unterminated Swift interpolation")
            parts.append(("expr", source[expression_start:index - 1], expression_start))
            continue
        if char == "\\" and index + 1 < len(source):
            text += source[index:index + 2]
            index += 2
            continue
        text += char
        index += 1
    raise ValueError("Unterminated Swift string")


def strings(source: str, offset: int = 0):
    """Yield literal spans; recurse into interpolation expressions."""
    index = 0
    while index < len(source):
        if source.startswith("//", index):
            end = source.find("\n", index)
            index = len(source) if end < 0 else end + 1
            continue
        if source.startswith("/*", index):
            depth = 1
            index += 2
            while index < len(source) and depth:
                if source.startswith("/*", index):
                    depth += 1
                    index += 2
                elif source.startswith("*/", index):
                    depth -= 1
                    index += 2
                else:
                    index += 1
            continue
        if source.startswith('"""', index):
            # No L10n.tr call currently uses a multiline/raw literal. Embedded
            # JS/SQL and documentation are not presentation copy.
            end = source.find('"""', index + 3)
            if end < 0:
                raise ValueError("Unterminated multiline Swift string")
            index = end + 3
            continue
        if source[index] == '"':
            end, parts = string_at(source, index)
            yield offset + index, offset + end, parts
            for part in parts:
                if part[0] == "expr":
                    yield from strings(part[1], offset + part[2])
            index = end
        else:
            index += 1


def format_key(parts) -> str:
    return "".join(decode_literal(part[1]).replace("%", "%%") if part[0] == "text" else "%@" for part in parts)


def system_key(parts) -> tuple[str, str]:
    """AppIntents preserves named tokens, not runtime %@ placeholders."""
    table = "Localizable"
    pieces = []
    for part in parts:
        if part[0] == "text":
            pieces.append(decode_literal(part[1]))
        elif part[1].strip() == ".applicationName":
            pieces.append("${applicationName}")
            table = "AppShortcuts"
        else:
            token = re.fullmatch(r"\\\.\$(\w+)", part[1].strip())
            if not token:
                raise ValueError("Unknown AppIntents summary token")
            pieces.append("${" + token[1] + "}")
    return table, "".join(pieces)


def placeholders(value: str) -> Counter:
    """Match object placeholders; literal %% is never an argument."""
    result = Counter()
    index = 0
    while index < len(value):
        if value[index] != "%":
            index += 1
            continue
        if value.startswith("%%", index):
            index += 2
            continue
        match = re.match(r"%(?:\d+\$)?@", value[index:])
        if not match:
            raise ValueError(f"Unsupported/unescaped format directive near {value[index:index + 12]!r}")
        result["object"] += 1
        index += len(match[0])
    return result


def catalog(path: Path) -> dict[str, str]:
    source = re.sub(r"/\*.*?\*/", "", path.read_text(), flags=re.DOTALL)
    entries = {}
    expression = re.compile(r'("(?:\\.|[^"\\])*")\s*=\s*("(?:\\.|[^"\\])*")\s*;')
    cursor = 0
    for match in expression.finditer(source):
        if source[cursor:match.start()].strip():
            raise ValueError(f"Unexpected .strings syntax in {path}")
        key, value = json.loads(match[1]), json.loads(match[2])
        if key in entries:
            raise ValueError(f"Duplicate catalog key: {key!r} in {path}")
        entries[key] = value
        cursor = match.end()
    if source[cursor:].strip():
        raise ValueError(f"Unexpected .strings syntax in {path}")
    return entries


def audit(report_unlocalized: bool = False):
    catalogs = {language: catalog(CATALOG_ROOT / f"{language}.lproj/Localizable.strings") for language in ("en", "zh-Hans")}
    errors = []
    for key in sorted(set(catalogs["en"]) | set(catalogs["zh-Hans"])):
        for language, values in catalogs.items():
            if key not in values:
                errors.append(f"{language}: missing catalog key {key!r}")
                continue
            try:
                if placeholders(key) != placeholders(values[key]):
                    errors.append(f"{language}: placeholder count differs for {key!r}")
            except ValueError as error:
                errors.append(f"{language}: {key!r}: {error}")
    paths = sorted(path for parent in (ROOT / "Packages/UPicKit/Sources", ROOT / "Apps", ROOT / "Extensions") for path in parent.rglob("*.swift") if "BrandIcon" not in path.name)
    calls = 0
    system_calls = 0
    candidates = []
    system_catalogs = {(target, language, table): catalog(ROOT / "Config/Localizations" / target / f"{language}.lproj/{table}.strings")
                       for target in ("uPic-macOS", "uPic-iOS") for language in ("en", "zh-Hans")
                       for table in ("Localizable", "AppShortcuts")}
    for (target, language, table), values in system_catalogs.items():
        for key, value in values.items():
            if Counter(re.findall(r"\$\{\w+\}", key)) != Counter(re.findall(r"\$\{\w+\}", value)):
                errors.append(f"{target}/{language}/{table}: system tokens differ for {key!r}")
    for path in paths:
        source = path.read_text()
        for start, end, parts in strings(source):
            prefix = source[max(0, start - 100):start]
            call = CALL.search(prefix)
            location = f"{path.relative_to(ROOT)}:{source.count(chr(10), 0, start) + 1}"
            if call:
                # L10n.text literals cannot interpolate: its runtime API accepts
                # existing keys, while tr uses its custom Message interpolation.
                if call[1] == "text" and any(part[0] == "expr" for part in parts):
                    errors.append(f"{location}: interpolated L10n.text requires manual review")
                    continue
                key = format_key(parts)
                calls += 1
                for language, values in catalogs.items():
                    if key not in values:
                        errors.append(f"{location}: {language} missing source key {key!r}")
            elif any(HAN.search(part[1]) for part in parts if part[0] == "text"):
                if path.parent == ROOT / "Apps/Shared" and path.name in ("UploadIntent.swift", "DestinationEntity.swift", "UploadRecordEntity.swift"):
                    table, key = system_key(parts)
                    system_calls += 1
                    for (target, language, candidate_table), values in system_catalogs.items():
                        if table == candidate_table and key not in values:
                            errors.append(f"{location}: {target}/{language}/{table} missing system key {key!r}")
                else:
                    line_prefix = source[source.rfind("\n", 0, start) + 1:start]
                    identifier = re.search(r"(?:accessibilityIdentifier|setAccessibilityIdentifier)\(\s*$", prefix)
                    # Native settings Pane stores stable labels and presents
                    # them through L10n.text; its values are not UI literals.
                    pane_key = "private enum Pane:" in line_prefix and format_key(parts) in catalogs["en"]
                    if report_unlocalized and not identifier and not pane_key:
                        candidates.append({"location": location, "key": format_key(parts)})
    return {"catalogKeys": {language: len(values) for language, values in catalogs.items()}, "literalCalls": calls,
            "systemResourceCalls": system_calls, "errors": errors, "unlocalizedReviewCandidates": candidates}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report-unlocalized", action="store_true")
    parser.add_argument("--json", action="store_true", help="Print machine-readable audit results")
    args = parser.parse_args()
    result = audit(args.report_unlocalized)
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(f"Runtime catalogs: {result['catalogKeys']}; literal calls: {result['literalCalls']}; system resource calls: {result['systemResourceCalls']}")
        for error in result["errors"]:
            print("ERROR:", error)
        for candidate in result["unlocalizedReviewCandidates"]:
            print("REVIEW:", candidate["location"], repr(candidate["key"]))
        print(f"Errors: {len(result['errors'])}; review candidates: {len(result['unlocalizedReviewCandidates'])}")
    return bool(result["errors"])


if __name__ == "__main__":
    raise SystemExit(main())
