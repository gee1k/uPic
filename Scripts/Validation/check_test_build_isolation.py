#!/usr/bin/env python3
"""Check actual Xcode compiler evidence before using uPic test-only storage.

This reads a complete, unformatted xcodebuild log. It never runs commands,
opens compiler response files, or prints source/log contents. Incremental logs
that did not compile AppModel are intentionally insufficient evidence.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import shlex
import sys
from typing import Iterable


DRIVER_HEADER = re.compile(r"^SwiftDriver(?: Compilation(?: Requirements)?)? UPicUI\b")
PACKAGE_CONFIGURATION = re.compile(r"(?:^|/)UPicKit\.build/([^/]+)/UPicUI(?:-[^/]*)?\.build(?:/|$)")
COMPILERS = {"swiftc", "swift-frontend"}
WRAPPERS = {"builtin-SwiftDriver", "builtin-Swift-Compilation", "builtin-Swift-Compilation-Requirements"}
SUCCESS = {"** BUILD SUCCEEDED **", "** TEST BUILD SUCCEEDED **", "** TEST SUCCEEDED **"}


class IsolationError(Exception):
    """Fixed, input-free diagnostics safe to show without exposing a build log."""


@dataclass(frozen=True)
class Evidence:
    compiler_commands: int
    app_model_compilations: int


def swift_arguments(tokens: list[str]) -> list[str]:
    """Remove Clang forwarding pairs so -Xcc -DDEBUG cannot pass as Swift DEBUG."""
    result = []
    index = 0
    while index < len(tokens):
        if tokens[index] in {"-Xcc", "-Xlinker", "-Xllvm"}:
            index += 2
        else:
            result.append(tokens[index])
            index += 1
    return result


def check_lines(lines: Iterable[str]) -> Evidence:
    headers = 0
    commands = 0
    app_models = 0
    succeeded = False
    debug_configuration = False
    for number, raw in enumerate(lines, 1):
        line = raw.strip()
        if line in SUCCESS:
            succeeded = True
        if line.startswith("** ") and ("FAILED" in line or "CANCELLED" in line):
            raise IsolationError(f"第 {number} 行：构建失败或取消，不能作为隔离验收证据。")
        if DRIVER_HEADER.match(line):
            headers += 1
        if (line.startswith("SwiftCompile ") and re.search(r"(?:^|[/\s\\])AppModel\.swift(?=[\s,\\]|$)", line)
                and "(in target 'UPicUI' from project 'UPicKit')" in line):
            app_models += 1

        # Tokenize only command-like lines, never arbitrary diagnostics or source.
        first = line.split(None, 1)[0] if line else ""
        command_name = first.rsplit("/", 1)[-1]
        if command_name not in COMPILERS | WRAPPERS | {"xcodebuild"}:
            continue
        try:
            tokens = shlex.split(line)
        except ValueError:
            raise IsolationError(f"第 {number} 行：无法解析编译命令；请使用未格式化的完整日志。") from None
        if command_name == "xcodebuild":
            for index, token in enumerate(tokens[:-1]):
                if token == "-configuration" and not tokens[index + 1].startswith("Debug"):
                    raise IsolationError(f"第 {number} 行：测试验收必须使用 Debug 或 Debug 前缀配置，不能使用 Release。")
            continue
        try:
            compiler_index = next(i for i, token in enumerate(tokens) if token.rsplit("/", 1)[-1] in COMPILERS)
        except StopIteration:
            continue
        arguments = swift_arguments(tokens[compiler_index + 1:])
        if not any(arguments[i:i + 2] == ["-module-name", "UPicUI"] for i in range(len(arguments) - 1)):
            continue
        commands += 1
        defines_debug = "-DDEBUG" in arguments or any(
            arguments[i:i + 2] == ["-D", "DEBUG"] for i in range(len(arguments) - 1))
        if not defines_debug:
            raise IsolationError(f"第 {number} 行：UPicUI 编译命令缺少 Swift -DDEBUG，包内测试专用隔离分支不会生效。")
        optimizations = [argument for argument in arguments if argument in {"-Onone", "-O", "-Osize", "-Ounchecked", "-Oplayground"}]
        if not optimizations or any(value != "-Onone" for value in optimizations):
            raise IsolationError(f"第 {number} 行：UPicUI 编译命令必须只使用 -Onone，不能使用优化构建。")
        for argument in arguments:
            match = PACKAGE_CONFIGURATION.search(argument)
            if match:
                if not match[1].startswith("Debug"):
                    raise IsolationError(f"第 {number} 行：UPicUI 包的实际构建路径不是 Debug 配置。")
                debug_configuration = True

    if not commands or (headers and commands < headers):
        raise IsolationError("未找到全部 UPicUI SwiftDriver 编译命令；请提供未格式化的完整构建日志。")
    if not debug_configuration:
        raise IsolationError("未找到 UPicUI 的 Debug 包构建路径，不能确认 Swift Package 配置映射。")
    if not app_models:
        raise IsolationError("日志未显示 UPicUI/AppModel.swift 实际编译；请用新的 DerivedData 目录重建，不能仅用增量日志验收。")
    if not succeeded:
        raise IsolationError("日志没有成功结束标记；请在 xcodebuild 完成后检查。")
    return Evidence(commands, app_models)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path, help="完整的原始 xcodebuild 文本日志")
    arguments = parser.parse_args()
    try:
        with arguments.log.open(encoding="utf-8", errors="replace") as log:
            evidence = check_lines(log)
    except OSError:
        print("FAIL：无法读取构建日志。", file=sys.stderr)
        return 1
    except IsolationError as error:
        print(f"FAIL：{error}", file=sys.stderr)
        return 1
    print(f"PASS：{evidence.compiler_commands} 条 UPicUI 编译命令均使用 Swift DEBUG / -Onone；"
          f"AppModel 实际编译及 Debug 包路径、构建成功标记已确认。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
