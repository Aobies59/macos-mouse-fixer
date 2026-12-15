#!/bin/bash
# Builds Mouse Fixer.app. Pass --install to copy it to /Applications and (re)start it.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Mouse Fixer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Resources/Info.plist "$APP/Contents/Info.plist"

swiftc -O -target arm64-apple-macos13.0 -o build/MouseFixer-arm64 Sources/main.swift
swiftc -O -target x86_64-apple-macos13.0 -o build/MouseFixer-x86_64 Sources/main.swift
lipo -create build/MouseFixer-arm64 build/MouseFixer-x86_64 -output "$APP/Contents/MacOS/MouseFixer"
rm build/MouseFixer-arm64 build/MouseFixer-x86_64

# A stable signing identity keeps the Accessibility permission across rebuilds.
# Falls back to ad-hoc signing (permission must then be re-granted after each rebuild).
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP (signed with: ${IDENTITY:-ad-hoc})"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x MouseFixer || true
    rm -rf "/Applications/Mouse Fixer.app"
    cp -R "$APP" /Applications/
    open "/Applications/Mouse Fixer.app"
    echo "Installed to /Applications and started."
fi
