<p align="center">
  <img src="assets/icon0.png" alt="go-ps4 application icon" width="160" height="160">
</p>

<h1 align="center">Go on PlayStation 4</h1>

<p align="center">
  Run Go 1.27 programs on a jailbroken PS4 with the OpenOrbis toolchain.
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-yellow.svg"></a>
  <a href="https://go.dev/dl/"><img alt="Go 1.27.x" src="https://img.shields.io/badge/Go-1.27.x-00ADD8?logo=go&logoColor=white"></a>
  <img alt="Target: x86_64-pc-freebsd12-elf" src="https://img.shields.io/badge/target-x86__64--freebsd12--elf-informational">
  <img alt="Tested with GoldHEN 2.4b18.2" src="https://img.shields.io/badge/PS4-GoldHEN%202.4b18.2-lightgrey">
  <a href="https://github.com/NoaCLB/go-ps4/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/NoaCLB/go-ps4"></a>
  <a href="https://github.com/NoaCLB/go-ps4/releases"><img alt="Package downloads" src="https://img.shields.io/github/downloads/NoaCLB/go-ps4/latest/IV0001-GHEL00000_00-GHEL000000100000.pkg"></a>
</p>

This repository contains the compatibility patches, linker script, build pipeline
and minimal C host needed to boot the Go runtime on a PlayStation 4. The console
kernel is based on FreeBSD 9 while Go targets FreeBSD 12, so the runtime's
system calls, `struct stat` ABI and network poller must be adapted before a Go
binary can start.

The build produces a regular PS4 package (`.pkg`). The included `hello`
application proves that the runtime, the scheduler, goroutines and channels are
operational on the console.

## Features

- Boots the Go 1.27 runtime from a C `main()` through the `c-archive` entry
  point, instead of relying on the loader to start Go.
- Runs goroutines and channels; the sample calls exported Go functions from C
  and waits on a channel created in Go.
- Implements the Go network poller on libkernel **equeues**, because raw
  `kqueue`/`kevent` system calls fail on this kernel.
- Translates the FreeBSD 9 `struct stat` layout (120 bytes) to the layout Go
  expects (224 bytes), and replaces the missing `fstatat` syscall.
- Falls back to `socket()` without `SOCK_NONBLOCK`/`SOCK_CLOEXEC`, and to
  `accept()` in place of the missing `accept4`.
- Provides the historical `pipe` syscall and a `/dev/urandom` fallback for the
  missing `pipe2` and `getrandom`.
- Generates an Orbis-compatible ELF layout: exactly two `PT_LOAD` segments, the
  first at `p_vaddr == 0`, and a non-empty `.init_array`.
- Reproducible Docker build using `xfangfang/pacbrew:250221`; the output is an
  installable package named `GoHelloPS4`.

Tested configuration:

| Component | Version |
| --- | --- |
| Go source | 1.27.4, target `x86_64-pc-freebsd12-elf` |
| Toolchain image | `xfangfang/pacbrew:250221` (OpenOrbis, clang/LLVM) |
| Console | PS4 with GoldHEN 2.4b18.2 (FTP on port 2121) |

## Table of contents

- [Features](#features)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Expected output](#expected-output)
- [How it works](#how-it-works)
- [Build and verification](#build-and-verification)
- [Configuration](#configuration)
- [Repository layout](#repository-layout)
- [Documentation](#documentation)
- [Known limitations](#known-limitations)
- [Contributing](#contributing)
- [License and credits](#license-and-credits)

## Requirements

- **Docker** with the ability to run the `xfangfang/pacbrew:250221` image.
- **Go 1.27.x source code**, not just the compiler: the patches modify
  `src/runtime`, `src/syscall`, `src/net` and `src/crypto/internal/sysrand`.
- A **jailbroken PS4 with GoldHEN**, FTP enabled on port 2121 and access to
  *Debug Settings → Game → Package Installer*.
- A POSIX shell (`bash`) to run the build scripts. On Windows, use WSL 2 with
  Docker Desktop integration.
- Network access on first build to pull the Docker image and download the Go
  source tarball.

Details: [Installation](docs/getting-started/installation.md).

## Quick start

A prebuilt package is available on the [releases page](https://github.com/NoaCLB/go-ps4/releases/latest).
The steps below build it from source.

```bash
# 1. Get the Go source tree (creates ~/.local/go)
curl -LO https://go.dev/dl/go1.27.4.src.tar.gz
mkdir -p ~/.local
tar -C ~/.local -xzf go1.27.4.src.tar.gz

# 2. Build the hello package
./build/build-hello.sh
# -> out/IV0001-GHEL00000_00-GHEL000000100000.pkg

# 3. Install on the console
#    - copy the .pkg to /data/pkg/ over FTP
#    - Settings > Debug Settings > Game > Package Installer
#    - launch "GoHelloPS4"
#    - read /data/go-ps4.log
```

A complete walkthrough with prerequisites and expected console output is in
[Quick start](docs/getting-started/quick-start.md).

## Expected output

The application writes its log to `/data/go-ps4.log`. A successful run
produces:

```text
0. .init_array constructor executed
== Go on PS4 (hello) ==
1. starting Go runtime...
2. Go runtime ready
3. GoAnswer() = 903 (expected 903)
4. GoRuntimeAlive() = 1 (expected 1)
== end ==
```

The lines are written by `examples/hello/hello.c`; `GoAnswer` and
`GoRuntimeAlive` are functions exported by `examples/hello/go/main.go`.

## How it works

```mermaid
flowchart LR
    subgraph Host["C host (hello.c)"]
        Ctor["early() constructor<br/>opens the log"]
        Main["main()"]
    end
    subgraph Runtime["Patched Go 1.27 runtime"]
        Rt0["_rt0_amd64_freebsd_lib"]
        Sched["Scheduler, GC,<br/>goroutines, channels"]
        Netpoll["netpoll on<br/>libkernel equeues"]
    end
    P["patches/*.sh<br/>(applied to a copy of GOROOT)"] --> Runtime
    M["patches/mklink.sh"] --> Linker["Orbis link script"]
    Main -->|calls once| Rt0
    Rt0 --> Sched
    Sched --> Netpoll
    Netpoll -->|sceKernelWaitEqueue| Kernel["PS4 kernel (FreeBSD 9)"]
    Kernel -->|events| Netpoll
    Linker --> Host
```

The build compiles the Go program as a `c-archive`, removes its `.init_array`
entry so that the C host controls startup, and calls
`_rt0_amd64_freebsd_lib(argc, argv)` with a valid `argv`/`envp`/`auxv` block.
From that point the Go runtime owns the scheduler and the network poller runs on
libkernel equeues.

Full explanation: [Architecture overview](docs/architecture/overview.md).

## Build and verification

```bash
make hello        # same as ./build/build-hello.sh
make verify       # applies the patches in Docker and compiles runtime/net/syscall
make clean        # removes out/
```

Individual checks:

```bash
bash patches/verify_netpoll_patch.sh   # patch application + compile check
bash patches/verify_stat_layout.sh     # struct stat offsets, Go vs PS4 SDK
```

`verify_stat_layout.sh` expects the Go source at `~/.local/go` and ignores
`GO_SRC`; see [Configuration](docs/getting-started/configuration.md).

The build script also verifies the generated `.oelf` before packaging: entry
point, first `LOAD` at `vaddr 0`, exactly two `LOAD` segments and a non-empty
`DT_INIT_ARRAY`. No package is produced if one of these checks fails. See
[Testing](docs/guides/testing.md).

## Configuration

| Variable / argument | Default | Used by | Purpose |
| --- | --- | --- | --- |
| `GO_SRC` | `~/.local/go` | `build-hello.sh`, verification scripts | Path to the Go 1.27.x source tree |
| `PACBREW_IMAGE` | `xfangfang/pacbrew:250221` | `build-hello.sh` | Docker image containing OpenOrbis |
| first positional argument | `./out` | `build-hello.sh` | Output directory for the `.pkg` |

Full reference, including script-level variables: [Configuration](docs/getting-started/configuration.md).

## Repository layout

| Path | Purpose |
| --- | --- |
| `assets/icon0.png` | Application icon, packaged as `sce_sys/icon0.png` |
| `build/build-hello.sh` | Host-side Docker build entry point |
| `build/inside-hello.sh` | Build steps executed inside the pacbrew image |
| `examples/hello/hello.c` | Minimal C host that starts and exercises the runtime |
| `examples/hello/go/` | Go module exporting `GoAnswer` and `GoRuntimeAlive` |
| `patches/patch_stat.sh` | FreeBSD 9 `struct stat` ABI and `fstat` translation |
| `patches/patch_socket.sh` | Socket flags and `accept4` fallbacks |
| `patches/patch_pipe.sh` | Historical `pipe` syscall (42) |
| `patches/patch_netpoll.sh` | Selects the pipe-based poller wakeup |
| `patches/patch_netpoll_orbis.sh` | Equeue network poller, `pipe2`/`getrandom` fallbacks, applies `patch_stat.sh` |
| `patches/orbis_shim.c` | C gateway to libkernel equeue imports |
| `patches/mklink.sh` | Orbis-compatible linker script generator |
| `patches/verify_*.sh` | Local verification scripts |
| `docs/` | Full documentation set |

## Documentation

| Guide | Contents |
| --- | --- |
| [Documentation index](docs/README.md) | Entry point for all documents |
| [Installation](docs/getting-started/installation.md) | Host, toolchain and console prerequisites |
| [Quick start](docs/getting-started/quick-start.md) | Build, install and run in five steps |
| [Configuration](docs/getting-started/configuration.md) | Environment variables, output paths, package identity |
| [Architecture overview](docs/architecture/overview.md) | Components, boot sequence, data flow |
| [Kernel compatibility](docs/architecture/kernel-compatibility.md) | FreeBSD 9 vs 12 differences and the patches that fix them |
| [Loader and linking](docs/architecture/loader-and-linking.md) | `create-fself` constraints and `mklink.sh` layout |
| [Development](docs/guides/development.md) | Build pipeline internals, porting another program |
| [Testing](docs/guides/testing.md) | Verification scripts and build-time checks |
| [Troubleshooting](docs/guides/troubleshooting.md) | Symptoms, causes and fixes |
| [C/Go API](docs/reference/api.md) | Startup contract, exported symbols, log format |
| [Contributing](docs/contributing.md) | Patch conventions and validation requirements |

## Known limitations

- No TUN/TAP device is available. The Go network stack uses host sockets through
  the equeue poller; applications that require a raw network interface cannot be
  supported as-is.
- The PS4 equeue is level-triggered (no `EV_CLEAR`). Filters are armed only when
  a goroutine parks and removed after delivery; without this, `EVFILT_WRITE`
  generates roughly 237,000 wakeups per second.
- Raw `kqueue`/`kevent` system calls return `EBUSY`; only the equeue path works.
- Binaries are large: about 6 MB for the `hello` example. Padding and Go runtime
  metadata account for most of the size.
- The patch scripts modify Go source with regular expressions and build tags.
  They are validated against Go 1.27.4 only; another minor release may require
  adjustments.
- Only the `hello` example is maintained in this repository. The patches are
  general, but other programs are not covered by tests.
- Console-side testing is manual. The repository verifies compilation and ELF
  layout, not runtime behavior on a specific firmware.

## Contributing

Changes to patches must keep the build reproducible and are expected to pass
`make verify` (or explain why it cannot run). Documentation must match the
implemented behavior. See [Contributing](docs/contributing.md).

## License and credits

The scripts, patches, documentation and examples in this repository are
distributed under the [MIT License](LICENSE). The application icon is an
adaptation of the Go gopher by Renee French, licensed under CC BY 4.0, and is
excluded from the MIT grant; see [NOTICE](NOTICE). Third-party projects are
listed in [NOTICE](NOTICE):

- Go is distributed under the BSD 3-Clause license (Copyright © The Go Authors).
  Patches adapt its source at build time; Go source is not redistributed here.
- The Go gopher was created by Renee French and is licensed under CC BY 4.0.
  `assets/icon0.png` is an adaptation of that artwork; see [NOTICE](NOTICE).
- OpenOrbis and the `xfangfang/pacbrew` image are third-party projects. No SDK,
  Sony or OpenOrbis binaries are included in this repository.

"PlayStation" and "PS4" are trademarks of Sony Interactive Entertainment. This
project is not affiliated with or endorsed by Sony.
