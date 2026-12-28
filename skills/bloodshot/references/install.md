# Install Bloodshot

Pick the row for the computer. Films are source code, so writing a new film always needs a
checkout. The checkout downloads a ready-made Blood compiler. Nothing here needs root.

| Computer | Use | For |
|---|---|---|
| macOS 15+, Apple Silicon | [Upstream's signed build](#macos) and an upstream checkout | Metal renders, and everything the other two can't do yet |
| Linux x86-64 | [The SmartSpatial fork](#linux) | NVIDIA GPUs |
| Windows x64 | [The SmartSpatial fork](#windows), experimental | NVIDIA GPUs |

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

## Linux

First see whether the fork has a ready-made build:

```sh
curl -fsS https://api.github.com/repos/SmartSpatial/bloodshot/releases/latest | grep browser_download_url
```

- **It lists a `linux-x64` file:** use it for `project`, `qa`, `demo` and the other commands in
  the macOS list. Check it against the release's `SHA256SUMS` before you run it.
- **It answers 404, or you are writing a film:** run this skill's own script.

```sh
bash <this skill>/scripts/setup-linux.sh "$PWD/bloodshot"
source "$PWD/bloodshot.tools/env.sh"         # in every new shell
cd bloodshot
./scripts/bloodshot verify copper_relay      # expect CLEAN, 150 frames
```

It clones the fork's `dev`, and puts a compiler, `glslc`, FFmpeg 8.1, wgpu-native and fonts next to
it in `bloodshot.tools` (about 3 GB). It needs `gcc`, `git`, `curl`, `tar`, `xz`, `bzip2` and
`unzip`. Run it again to update. On a network drive, builds are much faster from a local disk.

Don't run `bloodshot update` on Linux or Windows. It installs upstream's build, which has no NVIDIA
ray tracing.

## Windows

Needs Git, LLVM 19+, Visual Studio C++ Build Tools and the Windows SDK. Say which one is missing
instead of installing it for the user.

```powershell
git clone https://github.com/SmartSpatial/bloodshot.git; cd bloodshot
.\scripts\windows-setup.ps1        # add -RayQuery for NVIDIA ray tracing, if the script has it
.\scripts\bloodshot.cmd verify copper_relay
```

## Check the GPU

Run a 3D still and read the log:

```sh
./scripts/bloodshot build celadon
BLOODSHOT_GPU_INFO=1 ./target/celadon --still target/cup.png --at f57
```

| The log says | Meaning |
|---|---|
| `rays=hardware` | NVIDIA ray tracing cores are in use |
| `rays=shader` | The GPU renders without them: slower, same picture. The stock library is in use |
| No `rays=` at all | This checkout is older than hardware ray tracing |
| A CPU fallback and a reason | The scene uses something the GPU tracer can't draw yet |

NVIDIA ray tracing is landing in the fork's `dev` in steps. The setup script builds its library when
the checkout has `scripts/build-wgpu-native.sh` and the computer has an NVIDIA GPU.

## Choose Metal or NVIDIA

Linux and Windows don't yet have everything Metal has. Use a Mac for fire, exhaust, several smoke
plumes, impact and GPU liquid, OIDN denoising, or a scene that falls back to the CPU and is too slow.
`./scripts/bloodshot probe --json` lists what the installed version supports.
