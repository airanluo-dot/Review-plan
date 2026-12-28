#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
root="$(mktemp -d "$PWD/.build/transport-preview.XXXXXXXX")"
trap 'if [[ "$root" == "$PWD"/.build/transport-preview.* ]]; then rm -rf -- "$root"; fi' EXIT
compiler=(xcrun swiftc -target arm64-apple-macosx27.0 -swift-version 5)
"${compiler[@]}" -parse-as-library -emit-library -module-name StudyCore -package-name ReviewPlan \
    -emit-module -emit-module-path "$root/StudyCore.swiftmodule" Sources/StudyCore/*.swift -o "$root/libStudyCore.dylib"
"${compiler[@]}" -typecheck -I "$root" App/Support/Attachment*.swift
"${compiler[@]}" -parse-as-library -I "$root" -L "$root" -lStudyCore -Xlinker -rpath -Xlinker "$root" \
    App/Support/AttachmentLoader.swift script/test_cloud_transport_preview.swift -o "$root/probe"
"$root/probe" "$root"
