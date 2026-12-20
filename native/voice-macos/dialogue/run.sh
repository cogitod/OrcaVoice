#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export ORCA_BACKGROUND_LAUNCH=1 BOTIUM_ANALYTICS=false
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
one-build xcrun swiftc -D DIALOGUE_FIXTURE -parse-as-library SpeechPipeline.swift NativeSpeech.swift VoiceSession.swift Runtime.swift Tasks.swift CodexMemory.swift Breathe.swift Conductor.swift LocalContext.swift VoiceRouting.swift Conversation.swift Voice.swift Orb.swift Attention.swift dialogue/Dialogue.swift -o "$tmp/voice"
node dialogue/run.cjs "$tmp/voice" "$tmp"
