#!/bin/bash
# Checks what changing the lists does to the clipboard, the stored lists and their files, with the production AppController.
set -eu
cd "$(dirname "$0")/.."
make build
products=build/DerivedData/Build/Products/Debug
mkdir -p .tmp
swiftc -parse-as-library -swift-version 6 -default-isolation MainActor -I "$products" \
  "$products/PasteupCore.o" "$products/KeyboardShortcuts.o" \
  Pasteup/App/AppController.swift Pasteup/Clipboard/*.swift Pasteup/Storage/*.swift \
  Pasteup/UI/ClipRowView.swift Pasteup/UI/Picker*.swift Tests/ClipboardChecks.swift \
  -o .tmp/clipboard-checks
home="$PWD/.tmp/clipboard-checks-home"
# Also after a failure. A check makes a folder read-only, and only the storage folder is redirected, not the preferences.
cleanup() {
  if [ -d "$home" ]; then chmod -R u+w "$home"; rm -rf "$home"; fi
  rm -f "$HOME/Library/Preferences/clipboard-checks.plist"
}
cleanup
trap cleanup EXIT
CFFIXED_USER_HOME="$home" .tmp/clipboard-checks
