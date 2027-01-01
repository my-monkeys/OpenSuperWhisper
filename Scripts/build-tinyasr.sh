#!/usr/bin/env bash
#
# Build tinyASR's C static library as a static xcframework in OpenSuperWhisperCore/Binaries/:
#
#   TinyASR.xcframework   macOS arm64+x86_64, iOS arm64, iOS Simulator arm64+x86_64
#
# From the upstream Apache-2.0 source at a pinned commit (TINYASR_REV below), built with
# `--no-default-features --features c-api` (the no_std static library). That build has no Rust
# std, which does three things this repository needs:
#   - it does not collide with FluidAudio's NemoTextProcessing (text-processing-rs), whose Rust
#     std defines the same global `_rust_eh_personality` symbol; two std static libraries fail to
#     link with "duplicate symbol '_rust_eh_personality'";
#   - each slice is ~10 MB instead of ~48 MB;
#   - it only needs a C compiler and the Rust target's libcore (no platform libc/Rust std setup).
# The trade-off is that the no_std build is single-threaded (`tinyasr_set_threads` and
# `tinyasr_set_parallel_for` are no-ops) and loads models from bytes (`tinyasr_load`) rather than
# from paths (`tinyasr_load_file`). This slice loads the verified file into memory once when the
# engine starts and keeps the model loaded between dictations.
#
# Usage: Scripts/build-tinyasr.sh
#   Needs git, cargo, rustc and the rustup targets below (the script adds them when rustup is on
#   PATH). FORCE=1 rebuilds from a clean checkout.
#
# The output is gitignored like OSWNative.xcframework and SherpaOnnx.xcframework. A stamp of the
# pinned revision, headers, script, and cargo/rustc versions skips the rebuild when unchanged.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/Scripts/$(basename "$0")"
WORK="$ROOT/build-tinyasr"
SRC="$WORK/upstream"
OUT="$ROOT/OpenSuperWhisperCore/Binaries/TinyASR.xcframework"
STAMP="$WORK/.stamp"
TINYASR_REV="82df8aaa266baacd80f54f80459028dd24e55b31"
TINYASR_REPO="https://github.com/dkaraush/tinyasr.git"
TARGETS=(aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios)
FORCE="${FORCE:-0}"

log() { echo "==> build-tinyasr: $*"; }
fail() { echo "build-tinyasr: error: $*" >&2; exit 1; }

for tool in git cargo rustc lipo xcodebuild shasum; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is required"
done

# Add missing cross targets when rustup is available; a rustup proxy on PATH is the normal setup
# (CI's release lanes, dev Macs). A distribution cargo without rustup must have them installed.
if command -v rustup >/dev/null 2>&1; then
  installed="$(rustup target list --installed 2>/dev/null || true)"
  for target in "${TARGETS[@]}"; do
    if ! grep -qx "$target" <<<"$installed"; then
      log "installing Rust target $target"
      rustup target add "$target" >/dev/null
    fi
  done
fi

export MACOSX_DEPLOYMENT_TARGET=14.0
export IPHONEOS_DEPLOYMENT_TARGET=17.0

INPUTS="$( { shasum -a 256 <"$SCRIPT"
  shasum -a 256 <"$ROOT/ThirdParty/TinyASR/no-eh-personality-on-apple.patch"
  echo "$TINYASR_REV"; cargo --version; rustc --version; } | shasum -a 256 | cut -d' ' -f1)"

if [[ "$FORCE" != 1 && -d "$OUT" && -f "$STAMP" && "$(cat "$STAMP")" == "$INPUTS" ]]; then
  log "up to date, nothing to do (FORCE=1 rebuilds)"
  exit 0
fi

mkdir -p "$WORK" "$ROOT/OpenSuperWhisperCore/Binaries"
if [[ "$FORCE" == 1 ]]; then
  rm -rf "$WORK"
  mkdir -p "$WORK"
fi

if [[ ! -d "$SRC/.git" ]]; then
  log "fetching tinyasr @ $TINYASR_REV"
  git clone --filter=blob:none --no-checkout "$TINYASR_REPO" "$SRC" >/dev/null 2>&1
  git -C "$SRC" sparse-checkout init --cone
  git -C "$SRC" sparse-checkout set src include Cargo.toml LICENSE
fi
if ! git -C "$SRC" cat-file -e "$TINYASR_REV^{commit}" 2>/dev/null; then
  git -C "$SRC" fetch --depth 1 origin "$TINYASR_REV" >/dev/null 2>&1 \
    || fail "cannot fetch tinyasr $TINYASR_REV"
fi
git -C "$SRC" checkout --detach "$TINYASR_REV" >/dev/null 2>&1
[[ "$(git -C "$SRC" rev-parse HEAD)" == "$TINYASR_REV" ]] || fail "upstream checkout is not $TINYASR_REV"
# The pinned tree is Apache-2.0; refuse to build a tree whose license changed under us.
grep -q 'license = "Apache-2.0"' "$SRC/Cargo.toml" || fail "upstream Cargo.toml is not Apache-2.0 at $TINYASR_REV"
# Local patch: the no_std stub symbol rust_eh_personality is Android-only; on Apple it collides
# with the same global in FluidAudio's NemoTextProcessing static library (Rust std).
PATCH="$ROOT/ThirdParty/TinyASR/no-eh-personality-on-apple.patch"
if git -C "$SRC" apply --reverse --check "$PATCH" >/dev/null 2>&1; then
  :
elif git -C "$SRC" apply "$PATCH"; then
  log "applied apple no-eh-personality patch"
else
  fail "cannot apply $PATCH to tinyasr $TINYASR_REV"
fi

for target in "${TARGETS[@]}"; do
  log "$target: cargo build --no-default-features --features c-api"
  (cd "$SRC" && CARGO_TARGET_DIR="$WORK/target" cargo build --release \
    --no-default-features --features c-api --target "$target" 2>&1) \
    || fail "$target: cargo build failed"
  [[ -f "$WORK/target/$target/release/libtinyasr.a" ]] || fail "$target: libtinyasr.a missing"
done

HEADERS="$WORK/headers"
rm -rf "$HEADERS"
mkdir -p "$HEADERS"
cp "$SRC/include/tinyasr.h" "$SRC/include/tinylid.h" "$HEADERS/"
chmod u+w "$HEADERS"/*.h
cat >"$HEADERS/module.modulemap" <<'MAP'
module TinyASR {
    header "tinyasr.h"
    header "tinylid.h"
    export *
}
MAP

lipo -create \
  "$WORK/target/aarch64-apple-darwin/release/libtinyasr.a" \
  "$WORK/target/x86_64-apple-darwin/release/libtinyasr.a" \
  -output "$WORK/libtinyasr-mac.a"
lipo -create \
  "$WORK/target/aarch64-apple-ios-sim/release/libtinyasr.a" \
  "$WORK/target/x86_64-apple-ios/release/libtinyasr.a" \
  -output "$WORK/libtinyasr-sim.a"

rm -rf "$WORK/TinyASR.xcframework"
xcodebuild -create-xcframework \
  -library "$WORK/target/aarch64-apple-ios/release/libtinyasr.a" -headers "$HEADERS" \
  -library "$WORK/libtinyasr-sim.a" -headers "$HEADERS" \
  -library "$WORK/libtinyasr-mac.a" -headers "$HEADERS" \
  -output "$WORK/TinyASR.xcframework" >/dev/null

# The library must not pull Rust std in: a second std is exactly what breaks the link.
for lib in "$WORK/libtinyasr-mac.a" "$WORK/target/aarch64-apple-ios/release/libtinyasr.a"; do
  if nm -u "$lib" 2>/dev/null | grep -qE 'std-|core::panicking|rust_eh_personality'; then
    fail "$lib unexpectedly references Rust std"
  fi
done

rm -rf "$OUT"
mv "$WORK/TinyASR.xcframework" "$OUT"
printf '%s\n' "$INPUTS" >"$STAMP"
log "done: ${OUT#"$ROOT"/} (macOS arm64+x86_64, iOS arm64, iOS Simulator arm64+x86_64)"
