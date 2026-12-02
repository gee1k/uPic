#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if ! command -v xcodegen >/dev/null 2>&1; then
  echo 'Install XcodeGen (brew install xcodegen), then run this script again.' >&2
  exit 1
fi
xcodegen generate --spec project.yml
