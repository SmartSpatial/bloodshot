#!/bin/sh
# Install this fork's newest Linux x86-64 build unless it is already here, and print its folder.
# Run it at the start of every job and use the printed folder until the job ends:
#   build=$(sh fetch.sh) && export PATH="$build:$PATH"
# If an update fails it prints the last build used. It fails only when there is none.
set -eu
releases=${BLOODSHOT_FORK_RELEASES:-https://github.com/SmartSpatial/bloodshot/releases}
root=${BLOODSHOT_FORK_DIR:-$HOME/.local/opt/bloodshot-rtx}

mkdir -p "$root"
root=$(cd "$root" && pwd -P) # as /proc shows it
tmp=$(mktemp -d "$root/.new.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

keep() {
  # Each run touches the build it prints, so the last one used is the newest folder and is not removed.
  old=$(ls -td "$root"/[0-9]*/ 2> /dev/null | head -n 1)
  [ -n "$old" ] || { echo "fetch.sh: $1, and no build is installed" >&2; exit 1; }
  echo "fetch.sh: $1, so this is the last build used" >&2
  touch "$old"
  echo "${old%/}"
  exit 0
}
get() { curl -fsSL --retry 3 --connect-timeout 20 --speed-limit 1000 --speed-time 60 -o "$tmp/$2" "$releases/$1"; }

get latest/download/SHA256SUMS SHA256SUMS || keep "cannot get the latest release"
version=$(sed -n 's/^[0-9a-f]\{64\}  bloodshot-\([0-9][0-9A-Za-z.-]*\)-linux-x64\.tar\.gz$/\1/p' "$tmp/SHA256SUMS")
[ -n "$version" ] || keep "the latest release has no Linux build"

if [ ! -d "$root/$version" ]; then
  archive=bloodshot-$version-linux-x64.tar.gz
  get "download/$version/$archive" "$archive" || keep "cannot download $version"
  (cd "$tmp" && grep "  $archive\$" SHA256SUMS | sha256sum -c --status) || keep "$version has the wrong SHA-256"
  mkdir "$tmp/build"
  tar -xzf "$tmp/$archive" -C "$tmp/build" || keep "cannot unpack $version"
  [ "$("$tmp/build/bloodshot" --version)" = "bloodshot $version" ] || keep "$version does not start"
  # Another job may have installed it in the meantime.
  mv -T "$tmp/build" "$root/$version" 2> /dev/null || [ -d "$root/$version" ] || keep "cannot install $version"
fi
touch "$root/$version"
echo "$root/$version"

# Remove builds that no job asked for in a week and that nothing runs from. They go with $tmp, so
# that an interrupted removal never leaves half a build under its name.
find "$root" -mindepth 1 -maxdepth 1 -type d -mtime +6 2> /dev/null | while read -r dir; do
  find /proc/[0-9]*/exe -maxdepth 0 -lname "$dir/*" 2> /dev/null | grep -q . || mv "$dir" "$tmp/" || :
done
