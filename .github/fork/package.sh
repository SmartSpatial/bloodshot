#!/usr/bin/env bash
# Package the CLI with the patched wgpu-native, FFmpeg and the source commit for fork-builds.yml.
# Linux: run as root in a debian:12 container, because it installs FFmpeg into /usr/local.
# Windows: run in Git Bash after windows-setup.ps1 -RayQuery -FfmpegLicense lgpl.
# Usage: bash .github/fork/package.sh VERSION COMMIT OUT_DIR
set -euo pipefail

version=$1 commit=$2
mkdir -p "$3"
out=$(cd "$3" && pwd)
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dir=$tmp/build
mkdir "$dir"

linux() {
  local ffmpeg=ffmpeg-n8.1.3-1018-g945159fc5b-linux64-lgpl-shared-8.1
  curl -fsSL --retry 3 -o "$tmp/ffmpeg.tar.xz" \
    "https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/autobuild-2026-11-30-12-45/$ffmpeg.tar.xz"
  echo "179ac9ed630bb93420b17fd21a4c790cf32e10e6a171ea40decff096d103f727  $tmp/ffmpeg.tar.xz" | sha256sum -c -
  tar -xJf "$tmp/ffmpeg.tar.xz" -C /usr/local --strip-components=1 --no-same-owner
  ldconfig

  export CC=clang-19 BLOOD_CC=clang-19 WGPU_HOME="$PWD/target/wgpu-rays"
  bash scripts/build-wgpu-native.sh "$WGPU_HOME"
  bash scripts/package-cli.sh --target linux-x64 --version "$version" --out "$dir/bloodshot"

  # The machine supplies glibc, the C++ runtime, fonts and the GPU driver. Bring the rest.
  local system='/(ld-linux-x86-64|lib(c|m|mvec|dl|rt|pthread|resolv|stdc\+\+|gcc_s))\.so' lib pkg
  mkdir "$dir/lib" "$dir/licenses"
  cp /usr/local/bin/{ffmpeg,ffprobe} "$dir/"
  cp /usr/local/LICENSE.txt "$dir/licenses/ffmpeg"
  # ldd can't show two: wgpu-native loads libvulkan, and NVIDIA's driver loads libEGL.
  { ls /usr/lib/x86_64-linux-gnu/lib{vulkan,EGL}.so.1
    ldd "$dir"/{bloodshot,ffmpeg,ffprobe} | awk '$2 == "=>" { print $3 }'; } |
    grep -Ev "$system" | sort -u | while read -r lib; do
    cp -L "$lib" "$dir/lib/"
    [[ $lib != /usr/local/* ]] || continue
    pkg=$(dpkg -S "*/$(basename "$(readlink -f "$lib")")" | awk -F: 'NR == 1 { print $1 }')
    cp "/usr/share/doc/$pkg/copyright" "$dir/licenses/$pkg"
  done
  # RPATH, not RUNPATH: it also covers what these libraries load themselves.
  patchelf --force-rpath --set-rpath '$ORIGIN/lib' "$dir"/{bloodshot,ffmpeg,ffprobe}
  patchelf --force-rpath --set-rpath '$ORIGIN' "$dir"/lib/*
  ldd "$dir"/{bloodshot,ffmpeg,ffprobe} "$dir"/lib/* |
    awk -v own="$dir/lib/" '$2 == "=>" && index($3, own) != 1 { print $3 }' | { ! grep -Ev "$system"; }

  cp LICENSE THIRD-PARTY-NOTICES.md "$dir/"
  library=$dir/bloodshot
  archive=$out/bloodshot-$version-linux-x64.tar.gz
  pack() { tar -czf "$archive" --owner=0 --group=0 -C "$dir" .; }
  start() { env -i HOME="$tmp" PATH="$dir:/usr/bin:/bin" "$@"; }
  # Mesa's software Vulkan driver runs this. GitHub's Windows runners may have none.
  start BLOODSHOT_SPP=1 bloodshot demo celadon --still "$tmp/cup.png" --at f57
}

windows() {
  tar=$SYSTEMROOT/System32/tar.exe
  bash scripts/package-cli.sh --target windows-x64 --version "$version" --out "$tmp/cli.zip"
  "$tar" -xf "$(cygpath -w "$tmp/cli.zip")" -C "$(cygpath -w "$dir")"
  cp target/win/bin/{ffmpeg,ffprobe}.exe target/win/bin/{avfilter,avdevice}-*.dll "$dir/"
  library=$dir/wgpu_native.dll
  archive=$out/bloodshot-$version-windows-x64.zip
  pack() { "$tar" -a -cf "$(cygpath -w "$archive")" -C "$(cygpath -w "$dir")" .; }
  start() { env PATH="$dir:$(cygpath -u "$SYSTEMROOT")/System32" "$@"; }
}

case "$(uname -s)" in Linux) linux ;; *) windows ;; esac
echo "$commit" > "$dir/COMMIT"

# Start it with only its own folder and the system's on PATH.
grep -aq '(wgpu internal) MapRead' "$library" || { echo "package.sh: this is the stock wgpu-native" >&2; exit 1; }
[[ "$(start bloodshot --version | tr -d '\r')" == "bloodshot $version" ]]
start bloodshot probe --json > /dev/null
start ffmpeg -v error -f lavfi -i testsrc=d=0.1 -f null -
start ffprobe -v error -version > /dev/null
pack
ls -l "$archive"
