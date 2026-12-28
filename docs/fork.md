# Builds for this fork's agents

Each push to `dev` of [SmartSpatial/bloodshot](https://github.com/SmartSpatial/bloodshot) that
changes more than docs becomes one [GitHub release](https://github.com/SmartSpatial/bloodshot/releases)
with a Linux x86-64 and a Windows x64 build ([fork-builds.yml](../.github/workflows/fork-builds.yml)).
Both use the [patched wgpu-native](setup.md#linux-headless). A release appears only when both
builds path trace a frame through it, and the newest 10 stay. GitHub's runners have no GPU, so
software drivers do that: hardware ray tracing and NVENC stay untested until a build runs on an
NVIDIA card.

A run that fails can run again from the Actions page. If a newer build is out by then, it publishes
nothing. If GitHub refuses the release ("Resource not accessible by integration"), a later push
changed a workflow file, and that push's run publishes instead.

## Get the newest build

Install the fetch script once, then run it at the start of every job. It prints the folder of the
newest build. It downloads only when there is a new one, checks its SHA-256, and prints the last
build used if anything fails. Use the printed folder for the whole job: later fetches leave it
alone for at least a week, and for as long as a program in it runs.

```sh
# Linux, once
mkdir -p ~/.local/bin
curl -fsSL -o ~/.local/bin/bloodshot-fetch https://raw.githubusercontent.com/SmartSpatial/bloodshot/dev/.github/fork/fetch.sh
# Linux, every job
build=$(sh ~/.local/bin/bloodshot-fetch) && export PATH="$build:$PATH"
```

```powershell
# Windows, once
curl.exe -fsSL -o "$env:LOCALAPPDATA\bloodshot-fetch.ps1" https://raw.githubusercontent.com/SmartSpatial/bloodshot/dev/.github/fork/fetch.ps1
# Windows, every job
$build = powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\bloodshot-fetch.ps1"
if ($LASTEXITCODE -eq 0) { $env:PATH = "$build;$env:PATH" }
```

Builds go into `~/.local/opt/bloodshot-rtx` or `%LOCALAPPDATA%\bloodshot-rtx`. Set
`BLOODSHOT_FORK_DIR` to change that. The SHA-256 catches damaged downloads. It is not a signature.

## What a build can do

* It runs `demo`, `view`, `project` (JSON edits), `sheet`, `image`, `qa`, `measure` and `track`
  without a compiler. `ffmpeg` and `ffprobe` are in the same folder, so keep it on `PATH`.
* Encode with `--backend nvenc`, or `--codec h264_nvenc` or `hevc_nvenc` for projects. The
  included FFmpeg is the LGPL one, which has no libx264 or libx265.
* `BLOODSHOT_GPU_INFO=1` prints `rays=hardware` when a path-traced frame uses ray tracing
  hardware. If the `trace:` line has no `rays=`, that commit's tracer can't use it yet.
* The machine supplies the GPU driver, fonts, `glslc` for custom stamps and, on Linux, glibc 2.36
  or newer.

Writing, compiling or testing `.blood` films needs a source checkout. `COMMIT` in the build's
folder names the matching one:

```sh
git fetch https://github.com/SmartSpatial/bloodshot "$(cat "$build/COMMIT")" && git checkout --detach FETCH_HEAD
```

Follow [setup.md](setup.md) there, with `./scripts/build-wgpu-native.sh` or
`windows-setup.ps1 -RayQuery` for the same patched library.

## Updates and going back

Don't use `bloodshot update` or the install script from anoma.ly: they install upstream's builds.
`bloodshot update` refuses to replace a build from here, because it has no install receipt.
`bloodshot update --check` reports upstream's version, not ours.

To take back a bad build, delete its release. The next fetch returns to the one before it.
