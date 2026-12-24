#!/bin/bash
# Builds a universal (Apple silicon + Intel) ClaudeBudgetBar.app and dist/ClaudeBudgetBar-<version>.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' src/Info.plist)
APP=build/ClaudeBudgetBar.app

rm -rf build dist
mkdir -p "$APP/Contents/MacOS" build/slices dist

for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macosx13.0" src/main.swift -o "build/slices/$arch"
done
lipo -create build/slices/arm64 build/slices/x86_64 -output "$APP/Contents/MacOS/ClaudeBudgetBar"
cp src/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "architectures: $(lipo -archs "$APP/Contents/MacOS/ClaudeBudgetBar")"
"$APP/Contents/MacOS/ClaudeBudgetBar" --selftest | tail -1

ditto -c -k --keepParent "$APP" "dist/ClaudeBudgetBar-$VERSION.zip"
(cd dist && shasum -a 256 "ClaudeBudgetBar-$VERSION.zip" > "ClaudeBudgetBar-$VERSION.zip.sha256")
echo "built dist/ClaudeBudgetBar-$VERSION.zip"
