#!/bin/bash
# Explicit network test. This intentionally has no credentials or write paths.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
sha="$(git rev-parse HEAD)"
git diff --quiet "$sha" -- Examples/Starter || { echo 'Starter changed locally, stopping.' >&2; exit 1; }
swift build --target StudyStore --scratch-path .build/public-check
bin="$PWD/.build/public-check/debug"
xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx27.0 -I "$bin" \
    "$bin/StudyCore.o" "$bin/StudyStore.o" script/VerifyPublicSource.swift -o "$bin/PublicRead"
"$bin/PublicRead" "$sha" "$PWD/Examples/Starter"
