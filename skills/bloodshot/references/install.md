# Install Bloodshot

Pick the row for the computer. Films are source code, so writing a new film always needs a
checkout. The checkout downloads a ready-made Blood compiler. Nothing here needs root.

| Computer | Use | For |
|---|---|---|
| macOS 15+, Apple Silicon | [Upstream's signed build](#macos) and an upstream checkout | Metal renders, and everything the other two can't do yet |
| Linux x86-64 | The SmartSpatial fork: [ready-made](#ready-made-nvidia-builds), or [a checkout](#linux) to write films | NVIDIA GPUs |
| Windows x64 | The SmartSpatial fork: [ready-made](#ready-made-nvidia-builds), or [a checkout](#windows) to write films. Experimental | NVIDIA GPUs |

Keep Bloodshot in the job's own folder. Don't change a checkout that someone else is using.

## macOS

The ready-made program covers `view`, `demo`, `project`, `qa`, `sheet`, `image`, `track`,
`measure`, `performance` and `probe`:

```sh
curl -fsSL https://anoma.ly/release/bloodshot/cli/stable/install -o install-bloodshot.sh
sh install-bloodshot.sh        # checks the signature, installs ~/.local/bin/bloodshot
~/.local/bin/bloodshot --version
```

`BLOODSHOT_INSTALL_DIR=<folder>` installs elsewhere. `bloodshot update` keeps this one current.

To write or change a film, add a checkout. It needs Apple's Command Line Tools:

```sh
git clone https://github.com/anomalyco/bloodshot.git && cd bloodshot
./scripts/bloodshot setup
./scripts/bloodshot verify copper_relay      # expect CLEAN, 150 frames
```

## Ready-made NVIDIA builds

The fork publishes a Linux x86-64 and a Windows x64 build after each change. They run `demo`, `view`,
`project`, `sheet`, `image`, `qa`, `measure` and `track` without a compiler. Fetch the newest at the
start of every job. The script checks the download and keeps the last build if anything fails.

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

- **Always name the NVIDIA encoder.** Add `--backend nvenc` to every video render, or `--codec
  h264_nvenc` or `hevc_nvenc` to `project render`. These builds have no x264, so without it the
  render stops with `Unrecognized option 'x264-params'`. A source checkout has its own FFmpeg.
- **Don't run `bloodshot update` on Linux or Windows.** It is for upstream's builds, which have no
  NVIDIA ray tracing.
- To write a film, set up a checkout as below.

## Linux

Run this skill's own script:

```sh
bash <this skill>/scripts/setup-linux.sh "$PWD/bloodshot"
source "$PWD/bloodshot.tools/env.sh"         # in every new shell
cd bloodshot
./scripts/bloodshot verify copper_relay      # expect CLEAN, 150 frames
```

It clones the fork's `dev`, and puts a compiler, `glslc`, FFmpeg 8.1, wgpu-native and fonts next to
it in `bloodshot.tools` (about 3 GB). It needs `gcc`, `git`, `curl`, `tar`, `xz`, `bzip2` and
`unzip`. Run it again to update. On a network drive, builds are much faster from a local disk.

## Windows

Needs Git, LLVM 19+, Visual Studio C++ Build Tools and the Windows SDK. Say which one is missing
instead of installing it for the user.

```powershell
git clone https://github.com/SmartSpatial/bloodshot.git; cd bloodshot
.\scripts\windows-setup.ps1 -RayQuery     # builds the NVIDIA ray tracing library too
.\scripts\bloodshot.cmd verify copper_relay
```

## Check the GPU

Run a 3D still and read the log:

```sh
./scripts/bloodshot build celadon
BLOODSHOT_GPU_INFO=1 ./target/celadon --still target/cup.png --at f57
# with a ready-made build
BLOODSHOT_GPU_INFO=1 bloodshot demo celadon --still cup.png --at f57
```

| The log says | Meaning |
|---|---|
| `rays=hardware` | NVIDIA ray tracing cores are in use |
| `rays=shader` | The GPU renders without them: slower, same picture. The stock library is in use |
| No `rays=` at all | This checkout is older than hardware ray tracing |
| A CPU fallback and a reason | The scene uses something the GPU tracer can't draw yet |

`trace: denoiser on the GPU` should appear too on Linux. Without it, a 3D film takes several times
longer. On Windows it is off until a driver reset on an RTX 5090 is explained. Turn it on with
`BLOODSHOT_GPU_DENOISE=1` only on a computer that nobody else is using.

In a checkout, the setup script builds the ray tracing library when the computer has an NVIDIA GPU.

## Choose Metal or NVIDIA

Linux and Windows don't yet have everything Metal has. Use a Mac for fire, exhaust, several smoke
plumes, impact and GPU liquid, OIDN denoising, or a scene that falls back to the CPU and is too slow.
`./scripts/bloodshot probe --json` lists what the installed version supports.
