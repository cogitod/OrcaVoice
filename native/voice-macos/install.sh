#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
minimum=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
root="${ORCA_VOICE_INSTALL_ROOT:-$HOME/Applications}"
variant=public
if [[ "${1:-}" == --desktop ]]; then
  case "${ORCA_EMBED_BREATHE:-0}" in
    0) ;;
    1) variant=embedded ;;
    *) echo 'ORCA_EMBED_BREATHE must be 0 or 1' >&2; exit 2 ;;
  esac
  root="$PWD/.build/$variant"
fi
if [[ "${1:-}" == --stage ]]; then root="$root/.orca-voice-stage"; fi
target="$root/Orca Voice.app"
mkdir -p "$root"
[[ "${1:-}" == --desktop || ! -e "$target" ]] || { echo "Move the existing Orca Voice.app aside first." >&2; exit 1; }
tmp=$(mktemp -d "$root/.voice.XXXXXX")
trap 'find "$tmp" -depth -delete' EXIT
bundle="$tmp/Orca Voice.app"
mkdir -p "$bundle/Contents/MacOS"
mkdir -p "$bundle/Contents/Resources"
cp ../../resources/build/icon.png "$bundle/Contents/Resources/OrcaMark.png"
cp ../../resources/build/icon.icns "$bundle/Contents/Resources/"
cp Info.plist "$bundle/Contents/"
build=()
if command -v one-build >/dev/null; then build=(one-build); fi
${build[@]+"${build[@]}"} "${ORCA_NODE_MODULES:-../../node_modules}/esbuild/bin/esbuild" speech-worker.mjs --bundle --platform=node --format=esm --outfile="$bundle/Contents/Resources/worker.mjs"
node -p 'process.execPath' > "$bundle/Contents/Resources/node.path"
${build[@]+"${build[@]}"} xcrun swiftc -target "$(uname -m)-apple-macosx$minimum" -swift-version 5 -parse-as-library SpeechPipeline.swift NativeSpeech.swift VoiceSession.swift Runtime.swift Tasks.swift CodexMemory.swift Breathe.swift Conductor.swift LocalContext.swift VoiceRouting.swift Conversation.swift Attention.swift Voice.swift Orb.swift SpeechSubtitle*.swift Bubble.swift -o "$bundle/Contents/MacOS/OrcaVoice"
if [[ "$variant" == embedded ]]; then
  bash ../breathe-embedded/build.sh "$tmp"
fi
codesign --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
if [[ "${1:-}" == --desktop ]]; then
  if [[ -d "$target" ]]; then mv "$target" "$tmp/previous.app"; fi
  if [[ "$variant" == embedded ]]; then mv "$tmp"/orca-breathe.{node,cjs} "$root/"; fi
fi
mv "$bundle" "$target"
