#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$HOME/.hammerspoon"
app="$root/PushToTalk.app"
backup="$root/backup-orcavoice21"
test -f "$root/init.lua" && test -x "$app/Contents/MacOS/PushToTalk" || exit 1
test -f "$HOME/Applications/Orca Voice.app/Contents/Resources/worker.mjs" || exit 1
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = local.hammerspoon.PushToTalk
if pgrep -ix Hammerspoon >/dev/null; then
  echo "Quit Hammerspoon before upgrading its helper." >&2
  exit 1
fi
if test -e "$backup"; then
  echo "Previous backup already exists at $backup" >&2
  exit 1
fi
tmp=$(mktemp -d "$root/.upgrade.XXXXXXXX")
trap 'find "$tmp" -depth -delete' EXIT
next="$tmp/PushToTalk.app"
mkdir -p "$next/Contents/MacOS"
cp "$app/Contents/Info.plist" "$next/Contents/"
one-build xcrun swiftc -target "$(uname -m)-apple-macosx14.0" -O PushToTalk.swift -o "$next/Contents/MacOS/PushToTalk"
codesign --sign - "$next"
codesign --verify --strict "$next"
mkdir -m 700 "$backup"
cp "$root/PushToTalk.swift" "$backup/"
mv "$app" "$backup/"
if ! mv "$next" "$app"; then
  mv "$backup/PushToTalk.app" "$app"
  exit 1
fi
cp PushToTalk.swift "$root/PushToTalk.swift"
echo "Original helper preserved in $backup"
