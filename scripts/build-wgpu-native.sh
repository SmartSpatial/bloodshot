#!/usr/bin/env bash
# Build wgpu-native v29.0.1.1 with hardware ray queries for the wgpu path tracer, and
# with a fix for stale readbacks. Optional: everything also runs on the stock release.
# Runs on Linux x86-64 and arm64.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATCHES="$ROOT/scripts/patches"

TAG="v29.0.1.1"
COMMIT="6aed50955d934ac36049ba8d002034841633ae02"
# The exact wgpu-core in that release's Cargo.lock. Cargo ignores a patch to any other version.
CORE_VER="29.0.3"
CORE_SHA256="02da3ad1b568337f25513b317870960ef87073ea0945502e44b864b67a8c77b7"
RUSTUP_VER="1.29.4"

die() { printf 'build-wgpu-native.sh: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*" >&2; }

FORCE=0
DEST=""
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help)
      echo "usage: $0 [--force] [PREFIX]"
      echo "Build wgpu-native $TAG with hardware ray queries into PREFIX (default"
      echo "\$HOME/.local/opt/wgpu-29-rays), then point WGPU_HOME at it. Needs libclang, which"
      echo "LIBCLANG_PATH can locate. Rust is downloaded for the build and deleted after it."
      echo "--force rebuilds an up-to-date copy."
      exit 0
      ;;
    -*) die "unknown option $arg (see --help)" ;;
    *) [[ -z "$DEST" ]] || die "expected one PREFIX"; DEST="$arg" ;;
  esac
done
[[ -n "$DEST" || -n "${HOME:-}" ]] || die "HOME is unset; pass a PREFIX"
DEST="${DEST:-$HOME/.local/opt/wgpu-29-rays}"

case "$(uname -sm)" in
  "Linux x86_64")
    HOST=x86_64-unknown-linux-gnu
    RUSTUP_SHA256="dd881cd289f588cae10e098b675fe77e2dc66cba7246a2ef2381f33a0f363c13"
    ;;
  "Linux aarch64")
    HOST=aarch64-unknown-linux-gnu
    RUSTUP_SHA256="62688ed6e38d7331725d3d7d6029811188350be85d74f07f6edf22929a8a9125"
    ;;
  *) die "no build for $(uname -sm)" ;;
esac

PINS="$COMMIT $CORE_SHA256 $(cat "$PATCHES"/wgpu-*.patch | sha256sum | cut -d' ' -f1)"
if [[ $FORCE == 0 && -f "$DEST/.pins" && "$(cat "$DEST/.pins")" == "$PINS" ]]; then
  say "wgpu-native $TAG with ray queries ready ($DEST)."
  exit 0
fi
[[ ! -e "$DEST" || -f "$DEST/.pins" ]] || die "$DEST exists and is not from this script; pass another PREFIX"
for tool in curl git tar sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "missing $tool"
done

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/wgpu-rays.XXXXXX")"
trap 'rm -rf "$STAGE" "$DEST.new"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fetch() {
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$3" "$1" || die "failed to download $1"
  printf '%s  %s\n' "$2" "$3" | sha256sum -c - >/dev/null 2>&1 || die "SHA-256 verification failed for $1"
}
apply() { (cd "$STAGE/$1" && GIT_CEILING_DIRECTORIES="$STAGE" git apply "$PATCHES/$2.patch") || die "cannot apply $2.patch"; }

say "Downloading wgpu-native $TAG, wgpu-core $CORE_VER and Rust..."
git -c advice.detachedHead=false -c core.autocrlf=false clone -q --depth 1 --branch "$TAG" \
  https://github.com/gfx-rs/wgpu-native "$STAGE/wgpu-native"
[[ "$(git -C "$STAGE/wgpu-native" rev-parse HEAD)" == "$COMMIT" ]] || die "wgpu-native $TAG is not commit $COMMIT"
git -C "$STAGE/wgpu-native" submodule -q update --init --depth 1 ffi/webgpu-headers
fetch "https://static.crates.io/crates/wgpu-core/wgpu-core-$CORE_VER.crate" "$CORE_SHA256" "$STAGE/wgpu-core.crate"
mkdir "$STAGE/wgpu-core"
tar -xzf "$STAGE/wgpu-core.crate" -C "$STAGE/wgpu-core" --strip-components=1
fetch "https://static.rust-lang.org/rustup/archive/$RUSTUP_VER/$HOST/rustup-init" "$RUSTUP_SHA256" "$STAGE/rustup-init"

apply wgpu-core "wgpu-core-$CORE_VER-map-read-barrier"
apply wgpu-native wgpu-native-29.0.1.1-local-core
apply wgpu-native wgpu-native-29.0.1.1-acceleration-structures

if [[ -z "${LIBCLANG_PATH:-}" ]]; then
  clang="$(command -v "${BLOOD_CC:-clang}" 2>/dev/null)" || die "no clang found; set LIBCLANG_PATH to the folder that holds libclang"
  LIBCLANG_PATH="$(cd "$("$clang" -print-resource-dir)/../.." && pwd)"
fi
export LIBCLANG_PATH
export CARGO_HOME="$STAGE/cargo" RUSTUP_HOME="$STAGE/rustup" CARGO_TARGET_DIR="$STAGE/target"

say "Building wgpu-native with ray queries (a few minutes)..."
# Cargo installs the Rust version that wgpu-native's rust-toolchain.toml names.
chmod +x "$STAGE/rustup-init"
if ! ( "$STAGE/rustup-init" -y --no-modify-path --profile minimal --default-toolchain none --default-host "$HOST" &&
       cd "$STAGE/wgpu-native" && "$STAGE/cargo/bin/cargo" build --release --locked ) > "$STAGE/build.log" 2>&1; then
  tail -n 60 "$STAGE/build.log" >&2
  die "the wgpu-native build failed"
fi
OUT="$DEST.new"
rm -rf "$OUT"
mkdir -p "$OUT/include/webgpu" "$OUT/lib"
cp "$STAGE/target/release/libwgpu_native.a" "$OUT/lib/"
cp "$STAGE/wgpu-native/ffi/webgpu-headers/webgpu.h" "$STAGE/wgpu-native/ffi/wgpu.h" "$OUT/include/webgpu/"
# Cargo only warns when a [patch] goes unused, so look for the fix in the library.
grep -aq '(wgpu internal) MapRead' "$OUT/lib/libwgpu_native.a" || die "the built library does not contain the readback fix"
printf '%s\n' "$PINS" > "$OUT/.pins"
rm -rf "$DEST"
mv "$OUT" "$DEST"
say "wgpu-native $TAG with ray queries ready ($DEST)."
