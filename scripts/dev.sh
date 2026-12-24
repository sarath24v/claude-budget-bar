#!/bin/bash
# Local development helper (native architecture only).
#   dev.sh run | stop | test
#   dev.sh snapshot [used limit mode param monthlyCustom yyyy-MM-dd everyday]  card image to build/
#   dev.sh settings | info [same args]                                         settings page / info text image
#   dev.sh menubar                                                             menu bar indicator preview
cd "$(dirname "$0")/.."
APP=build/ClaudeBudgetBar.app
BIN=$APP/Contents/MacOS/ClaudeBudgetBar

build() {
  mkdir -p "$APP/Contents/MacOS"
  swiftc -O src/main.swift -o "$BIN" || exit 1
  cp src/Info.plist "$APP/Contents/Info.plist"
  codesign --force --sign - "$APP" 2>/dev/null
}

case "$1" in
  run) pkill -x ClaudeBudgetBar 2>/dev/null; build && open "$APP" ;;
  stop) pkill -x ClaudeBudgetBar ;;
  test) build && "$BIN" --selftest ;;
  snapshot) shift; build && "$BIN" --snapshot build/card.png "$@" ;;
  settings) shift; build && "$BIN" --snapshot-settings build/settings.png "$@" ;;
  info) shift; build && "$BIN" --snapshot-info build/info.png "$@" ;;
  menubar) build && "$BIN" --preview-menubar build/menubar.png ;;
  *) sed -n '2,7p' "$0" ;;
esac
