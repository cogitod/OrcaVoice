#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
minimum=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
root="$HOME/Applications"
if [[ "${1:-}" == --desktop ]]; then root="$PWD/.build"; fi
if [[ "${1:-}" == --stage ]]; then root="$root/.orca-voice-stage"; fi
target="$root/Orca Voice.app"
mkdir -p "$root"
[[ ! -e "$target" ]] || { echo "Move the existing Orca Voice.app aside first." >&2; exit 1; }
tmp=$(mktemp -d "$root/.voice.XXXXXX")
trap 'if [[ -d "$bundle" ]]; then find "$bundle" -depth -delete; fi; rmdir "$tmp"' EXIT
bundle="$tmp/Orca Voice.app"
mkdir -p "$bundle/Contents/MacOS"
mkdir -p "$bundle/Contents/Resources"
cp ../../resources/build/icon.png "$bundle/Contents/Resources/OrcaMark.png"
cp ../../resources/build/icon.icns "$bundle/Contents/Resources/"
cp Info.plist "$bundle/Contents/"
build=()
if command -v one-build >/dev/null; then build=(one-build); fi
${build[@]+"${build[@]}"} ../../node_modules/.bin/esbuild speech-worker.mjs --bundle --platform=node --format=esm --outfile="$bundle/Contents/Resources/worker.mjs"
node -p 'process.execPath' > "$bundle/Contents/Resources/node.path"
${build[@]+"${build[@]}"} xcrun swiftc -target "$(uname -m)-apple-macosx$minimum" -swift-version 5 -parse-as-library SpeechPipeline.swift NativeSpeech.swift VoiceSession.swift Runtime.swift Tasks.swift Breathe.swift Conductor.swift LocalContext.swift VoiceRouting.swift Conversation.swift Attention.swift Voice.swift Orb.swift SpeechSubtitle*.swift Bubble.swift -o "$bundle/Contents/MacOS/OrcaVoice"
codesign --sign - "$bundle"
codesign --verify --strict "$bundle"
mv "$bundle" "$target"
