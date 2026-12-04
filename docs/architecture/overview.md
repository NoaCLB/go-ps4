# Architecture overview

## Scope

The project ports the Go 1.27 runtime to the PlayStation 4 kernel, which is based
on FreeBSD 9, while Go targets FreeBSD 12. Two problems must be solved together:

1. **Kernel compatibility.** Several system calls and structures used by the Go
   runtime are missing or changed on this kernel.
2. **Loader compatibility.** The Orbis loader and `create-fself` impose segment
   and entry-point rules that a Go `c-archive` does not satisfy by default.

The result is a PS4 package containing a small C host, a patched Go runtime
archive and a linker script generated for the Orbis loader.

## Components

| Component | Path | Responsibility |
| --- | --- | --- |
| C host | `examples/hello/hello.c` | Opens the log, builds the startup block, calls `_rt0`, calls exported Go functions |
| Go module | `examples/hello/go/` | Exports `GoAnswer` and `GoRuntimeAlive` with `//export` |
| Host build script | `build/build-hello.sh` | Validates the environment, runs the container, reports the package |
| In-container build | `build/inside-hello.sh` | Copies GOROOT, applies patches, builds, links, verifies, packages |
| Runtime patches | `patches/patch_*.sh` | Adapt syscalls, `struct stat`, sockets, pipes, randomness and the poller |
| Equeue shim | `patches/orbis_shim.c` | C wrappers around libkernel equeue imports |
| Linker script generator | `patches/mklink.sh` | Rewrites the OpenOrbis `link.x` for the Go archive and the loader |
| Verification | `patches/verify_*.sh` | Compile checks and ABI offset checks |

## Boot sequence

```mermaid
sequenceDiagram
    participant L as PS4 loader
    participant C as C host (hello.c)
    participant G as Go runtime
    participant K as libkernel / kernel
    L->>C: map segments and run .init_array
    C->>C: early() opens /data/go-ps4.log and dup2 stdout/stderr
    L->>C: call main()
    C->>G: _rt0_amd64_freebsd_lib(1, argv)
    G->>G: start runtime on a dedicated thread
    G-->>C: return to the C caller
    C->>G: GoAnswer()
    G-->>C: 903
    C->>G: GoRuntimeAlive()
    G->>G: create goroutine and channel
    G-->>C: 1
    C->>C: write final log lines
    K-->>G: equeue events when the network is used
```

The C host calls `_rt0_amd64_freebsd_lib` exactly once. The startup block it
passes is described in the [C/Go API reference](../reference/api.md#startup-contract).

## Why a C host

The Go archive is built with `-buildmode=c-archive`, which normally relies on an
`.init_array` entry to start the runtime. Two loader constraints make this
unusable:

- The loader requires a non-empty `.init_array` in the final ELF, but the Go
  entry must not be the constructor that starts the runtime: it would start
  before the C host is ready and with the wrong arguments.
- The linker script must discard `.note.go.buildid`, otherwise the first `LOAD`
  segment is pushed away from `vaddr 0`.

The build therefore removes `.init_array` from the Go archive, keeps a small C
constructor for the loader, and starts the runtime explicitly from `main()`.
See [Loader and linking](loader-and-linking.md).

## Runtime model

- The runtime is started on its own thread by `_rt0`; the C thread continues in
  `main()`.
- Exported Go functions can be called from the C host and from other threads.
- Goroutines and channels are exercised by `GoRuntimeAlive`, which sends on an
  unbuffered channel from a new goroutine.
- `GOTRACEBACK=all` is passed to the runtime so panic traces list every
  goroutine.

## Network path

All network I/O ultimately goes through the Go network poller:

```mermaid
flowchart LR
    A["net.Listen / net.Dial"] --> B["syscall.socket"]
    B --> C["runtime.netpollopen"]
    C --> D["sceKernelAddReadEvent"]
    E["goroutine parks"] --> F["netpollarm(pd, mode)"]
    F --> D
    D --> G["sceKernelWaitEqueue"]
    G --> H["netpollready"]
    H --> I["goroutine runs"]
```

The kernel does not implement `kqueue`/`kevent` system calls, but libkernel
exports equeue functions with the same semantics, and `OrbisKernelEvent` is
layout-compatible with `struct kevent`. `patch_netpoll_orbis.sh` therefore
replaces `runtime/netpoll_kqueue.go` with an implementation that calls those
imports through assembly stubs and the C shim.

The PS4 equeue is level-triggered. A permanently registered `EVFILT_WRITE`
filter produces about 237,000 wakeups per second. The patched runtime arms a
filter only when a goroutine is about to park and removes it after delivery.

Details: [Kernel compatibility](kernel-compatibility.md).

## Build flow

```mermaid
flowchart TB
    A["build/build-hello.sh"] -->|docker run| B["build/inside-hello.sh"]
    B --> C["cp -a /go /tmp/goroot"]
    C --> D["patch_pipe.sh"]
    D --> E["patch_netpoll.sh"]
    E --> F["patch_netpoll_orbis.sh<br/>+ patch_stat.sh"]
    F --> G["patch_socket.sh"]
    G --> H["go build -buildmode=c-archive"]
    H --> I["llvm-objcopy<br/>globalize _rt0, drop .init_array"]
    I --> J["mklink.sh generates link.x"]
    J --> K["clang hello.c + orbis_shim.c<br/>ld.lld"]
    K --> L["create-fself"]
    L --> M["ELF criteria checks"]
    M --> N["param.sfo, create-gp4,<br/>pkg_build"]
    N --> O[".pkg"]
```

The pipeline is documented step by step in
[Development](../guides/development.md).

## Design decisions

| Decision | Rationale |
| --- | --- |
| Patch a copy of GOROOT inside the container | The host Go tree stays untouched and builds are reproducible from a pristine source |
| Express fixes as scripts instead of a Go fork | The deltas stay reviewable and can target a specific Go release |
| Use libkernel equeues for the poller | Raw `kqueue`/`kevent` syscalls fail with `EBUSY`, but the equeue API is exported by libkernel |
| Route runtime → libkernel calls through a C shim | The runtime cannot use cgo; clang generates the correct call sequence for the PS4 ABI |
| Keep a C constructor | The loader rejects images without `.init_array`, and the constructor also redirects the log early |
| Verify the ELF before packaging | A wrong segment layout produces a black screen with no useful error on the console |

## Boundaries and unknowns

- The repository is validated against Go 1.27.4 and GoldHEN 2.4b18.2 only.
- The patch scripts match specific build tags and function bodies in the Go
  source; a different Go release can break them.
- No automated test runs on a console. Console behavior is validated manually
  through `/data/go-ps4.log`.
- The exact firmware range that exposes the equeue imports is not documented
  here; only the tested configuration is claimed.
