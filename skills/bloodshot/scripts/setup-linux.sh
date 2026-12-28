#!/usr/bin/env bash
# Set up Bloodshot from the SmartSpatial fork on Linux x86-64, without root.
#   setup-linux.sh [DIR]     DIR is the checkout, default ~/bloodshot
# Everything it downloads goes to DIR.tools. Run `source DIR.tools/env.sh` in each new
# shell before any Bloodshot command. Re-running updates the checkout and keeps the tools.
# BLOODSHOT_RAYS=0 skips the NVIDIA ray tracing library, BLOODSHOT_REF picks another branch.
set -euo pipefail

DIR="$(realpath -m "${1:-$HOME/bloodshot}")"
T="$DIR.tools"
REF="${BLOODSHOT_REF:-dev}"
GH=https://github.com
die() { echo "setup-linux.sh: $*" >&2; exit 1; }
say() { echo "== $*" >&2; }

[[ "$(uname -sm)" == "Linux x86_64" ]] || die "needs Linux x86-64"
for c in avx2 bmi2; do grep -qw "$c" /proc/cpuinfo || die "the Blood compiler needs a CPU with $c"; done
for c in gcc git curl tar xz bzip2 unzip sha256sum; do
  command -v "$c" >/dev/null || die "missing $c: ask the computer's owner to install it"
done
mkdir -p "$T"/{dl,bin,fonts,ffmpeg,wgpu}

# get SHA256 URL FILE: download once, never keep a file that does not match.
get() {
  local f="$T/dl/$3"
  if [[ ! -f "$f" ]]; then
    curl -fsSL --retry 3 -o "$f.part" "$2" || die "could not download $2"
    mv "$f.part" "$f"
  fi
  echo "$1  $f" | sha256sum -c --quiet || { rm -f "$f"; die "checksum mismatch: $2"; }
}

say "compiler, glslc and libraries (conda-forge)"
get 443d1d661dae658b6759b11202ab3f914678e4a0fff571d27c0d574182d1b520 \
  $GH/mamba-org/micromamba-releases/releases/download/2.10.0-0/micromamba-linux-64 micromamba
PKGS=('clang>=20,<23' libclang lld llvm-tools shaderc libvulkan-loader libvulkan-headers
  vulkan-tools wayland wayland-protocols libxkbcommon libxcb xorg-xorgproto fontconfig harfbuzz
  freetype fribidi icu libgl-devel libegl-devel libglu cairo libpng libexif zlib pkg-config
  util-linux jq)
if [[ "$(cat "$T/env/.done" 2>/dev/null)" != "${PKGS[*]}" ]]; then
  install -m755 "$T/dl/micromamba" "$T/bin/micromamba"
  rm -rf "$T/env"
  MAMBA_ROOT_PREFIX="$T/mamba" "$T/bin/micromamba" create -y -q -p "$T/env" \
    -c conda-forge --override-channels "${PKGS[@]}"
  rm -rf "$T/mamba"
  echo "${PKGS[*]}" > "$T/env/.done"
fi

say "FFmpeg 8.1, wgpu-native and fonts"
if [[ ! -x "$T/ffmpeg/bin/ffmpeg" ]]; then
  F=ffmpeg-n8.1.3-1018-g945159fc5b-linux64-gpl-shared-8.1.tar.xz
  get e74164b65c9ea1487ace76af2c1ff7b3b1476bd4d62bd584b0fd986e0a8f3222 \
    $GH/FFmpeg-Builds/FFmpeg-Builds/releases/download/autobuild-2026-11-30-12-45/$F $F
  tar -xJf "$T/dl/$F" -C "$T/ffmpeg" --strip-components=1
fi
if [[ ! -f "$T/wgpu/lib/libwgpu_native.a" ]]; then
  get 95a4d90c071005a98d03eab348beaa6b07e16eb00d1dcdb9f8348f75eb97ec5a \
    $GH/gfx-rs/wgpu-native/releases/download/v29.0.1.1/wgpu-linux-x86_64-release.zip wgpu.zip
  unzip -qo "$T/dl/wgpu.zip" -d "$T/wgpu"
fi
if [[ ! -f "$T/fonts/.done" ]]; then
  get fa9ca4d13871dd122f61258a80d01751d603b4d3ee14095d65453b4e846e17d7 \
    $GH/dejavu-fonts/dejavu-fonts/releases/download/version_2_37/dejavu-fonts-ttf-2.37.tar.bz2 dejavu.tar.bz2
  get 0c34df072a3fa7efbb7cbf34950e1f971a4447cffe365d3a359e2d4089b958f5 \
    $GH/notofonts/latin-greek-cyrillic/releases/download/NotoSans-v2.015/NotoSans-v2.015.zip noto.zip
  tar -xjf "$T/dl/dejavu.tar.bz2" -C "$T/fonts"
  unzip -qoj "$T/dl/noto.zip" 'NotoSans/hinted/ttf/*' -d "$T/fonts/noto"
  touch "$T/fonts/.done"
fi

# Blood clears CPATH and LIBRARY_PATH, so this wrapper passes the private prefix as flags.
# It keeps the system's own glibc and GCC runtime.
cat > "$T/bin/clang" <<EOF
#!/bin/sh
T='$T'
base="--no-default-config --target=x86_64-linux-gnu --sysroot=/ --gcc-install-dir=$(dirname "$(gcc -print-libgcc-file-name)") -Qunused-arguments"
inc="-isystem \$T/ffmpeg/include"
for d in '' /freetype2 /harfbuzz /fribidi; do inc="\$inc -isystem \$T/env/include\$d"; done
link="-Wl,--disable-new-dtags"
for d in ffmpeg env; do link="\$link -L\$T/\$d/lib -Wl,-rpath,\$T/\$d/lib"; done
for a in "\$@"; do
  case "\$a" in
    --version|-dump*|-print-*|--help|-E|-c|-S|-fsyntax-only|-M|-MM) link= ;;
  esac
done
[ "\$*" = -v ] && link=
exec "\$T/env/bin/clang" \$base \$inc "\$@" \$link
EOF
chmod +x "$T/bin/clang"

cat > "$T/env.sh" <<EOF
# source this before any Bloodshot command
case ":\$PATH:" in *":$T/bin:"*) ;; *) export PATH="$T/bin:$T/ffmpeg/bin:\$PATH:$T/env/bin" ;; esac
export CC="$T/bin/clang" BLOODSHOT_CC="$T/bin/clang" LIBCLANG_PATH="$T/env/lib"
export WGPU_HOME="$T/wgpu"
[ -f "$T/wgpu-rays/lib/libwgpu_native.a" ] && export WGPU_HOME="$T/wgpu-rays"
for f in /etc/vulkan/icd.d/nvidia_icd.json /usr/share/vulkan/icd.d/nvidia_icd.json; do
  [ -f "\$f" ] && export VK_DRIVER_FILES="\$f" && break
done
true
EOF
D="${XDG_DATA_HOME:-$HOME/.local/share}/bloodshot"
mkdir -p "$D"
[[ -e "$D/fonts" ]] || ln -s "$T/fonts" "$D/fonts"

say "Bloodshot ($REF)"
if [[ -d "$DIR/.git" ]]; then
  git -C "$DIR" fetch -q origin "$REF"
  git -C "$DIR" merge --ff-only FETCH_HEAD || die "$DIR has its own commits: update it by hand"
else
  git clone -q --depth 50 -b "$REF" $GH/SmartSpatial/bloodshot.git "$DIR"
fi
# shellcheck source=/dev/null
source "$T/env.sh"
cd "$DIR"
./scripts/bloodshot setup

if [[ "${BLOODSHOT_RAYS:-1}" != 0 && -f scripts/build-wgpu-native.sh ]] && nvidia-smi -L >/dev/null 2>&1; then
  say "NVIDIA ray tracing library (a few minutes the first time)"
  ./scripts/build-wgpu-native.sh "$T/wgpu-rays"
  source "$T/env.sh"
fi

say "check"
./scripts/bloodshot verify copper_relay
say "ready: source $T/env.sh && cd $DIR"
