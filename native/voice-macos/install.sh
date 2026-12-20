#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=14.0
target="$HOME/Applications/Orca Voice.app"
mkdir -p "$HOME/Applications"
[[ ! -e "$target" ]] || { echo "Move the existing Orca Voice.app aside first." >&2; exit 1; }
tmp=$(mktemp -d "$HOME/Applications/.voice.XXXXXX")
trap 'if [[ -d "$bundle" ]]; then find "$bundle" -depth -delete; fi; rmdir "$tmp"' EXIT
bundle="$tmp/Orca Voice.app"
mkdir -p "$bundle/Contents/MacOS"
mkdir -p "$bundle/Contents/Resources"
cp ../../resources/build/icon.png "$bundle/Contents/Resources/OrcaMark.png"
cp ../../resources/build/icon.icns "$bundle/Contents/Resources/"
cp Info.plist "$bundle/Contents/"
build=()
if command -v one-build >/dev/null; then build=(one-build); fi
${build[@]+"${build[@]}"} xcrun swiftc -swift-version 5 -parse-as-library Tasks.swift Conversation.swift Attention.swift Voice.swift Orb.swift SpeechSubtitle*.swift Bubble.swift -o "$bundle/Contents/MacOS/OrcaVoice"
codesign --sign - "$bundle"
codesign --verify --strict "$bundle"
mv "$bundle" "$target"
