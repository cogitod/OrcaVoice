#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:$PATH"
revision=dbf58cb74f440b6b0483f2d1d8ff9deba1c2399a
source_dir="${ORCA_BREATHE_SOURCE:-../../../Cogito/BreatheMCP}"
tree=$(git -C "$source_dir" rev-parse --verify "$revision^{tree}")
export BREATHE_BUILD_REVISION="$revision" BREATHE_BUILD_TREE="$tree"
stage=$(mktemp -d)
trap 'find "$stage" -depth -delete' EXIT
crate="$stage/OrcaVoice/native/breathe-embedded"
mkdir -p "$crate" "$stage/Cogito/BreatheMCP"
cp -R Cargo.toml Cargo.lock src "$crate/"
git -C "$source_dir" archive "$revision" Cargo.toml Cargo.lock build.rs crates src |
  tar -xf - -C "$stage/Cogito/BreatheMCP"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.build/target}"
target="$CARGO_TARGET_DIR"
out="${1:-../voice-macos/.build/embedded}"
profile="${ORCA_NATIVE_PROFILE:-release}"
case "$profile" in
  debug) args=() ;;
  release) args=(--release) ;;
  *) exit 2 ;;
esac
build=()
if command -v one-build >/dev/null; then build=(one-build); fi
${build[@]+"${build[@]}"} cargo build --locked --manifest-path "$crate/Cargo.toml" "${args[@]}"
include=$(node -p 'require("node:path").resolve(process.execPath,"../../include/node")')
mkdir -p "$out"
${build[@]+"${build[@]}"} xcrun clang -bundle -undefined dynamic_lookup -I"$include" addon.c \
  "$target/$profile/liborca_breathe.a" -framework Security -framework CoreFoundation \
  -framework SystemConfiguration -framework IOKit -lc++ -liconv \
  -Wl,-exported_symbol,_napi_register_module_v1 -Wl,-exported_symbol,_node_api_module_get_api_version_v1 \
  -o "$out/orca-breathe.node"
codesign --force --sign - "$out/orca-breathe.node"
cp worker.cjs "$out/orca-breathe.cjs"
