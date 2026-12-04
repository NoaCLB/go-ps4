# Configuration

The build is configured through environment variables, one positional argument
and a few constants inside `build/inside-hello.sh`. This page lists the values
that the scripts actually read; there is no configuration file.

## Host build (`build/build-hello.sh`)

| Name | Default | Description |
| --- | --- | --- |
| `GO_SRC` | `$HOME/.local/go` | Path to a Go 1.27.x **source** tree. The script checks for `src/runtime/runtime2.go`. |
| `PACBREW_IMAGE` | `xfangfang/pacbrew:250221` | Docker image used for the build. Pulled automatically if absent. |
| `$1` (positional) | `$ROOT/out` | Output directory. Created if missing; resolved to an absolute path. |

Examples:

```bash
# Custom Go source and output directory
GO_SRC=/opt/go-src/go ./build/build-hello.sh /tmp/ps4-out

# Custom toolchain image
PACBREW_IMAGE=registry.example.com/pacbrew:custom ./build/build-hello.sh
```

The repository root, `$GO_SRC` and the output directory are mounted into the
container as `/repo` (read-only), `/go` (read-only) and `/out` (read-write).

## In-container build (`build/inside-hello.sh`)

These variables are set by `build/build-hello.sh` or defaulted by the script.
They are only useful when running the script manually inside the image.

| Name | Default | Description |
| --- | --- | --- |
| `REPO` | `/repo` | Repository mount, read-only |
| `OUT` | `/out` | Package output directory |
| `OPENORBIS` / `IMG` | `/opt/pacbrew/ps4/openorbis` | OpenOrbis SDK root |
| `GOROOT` | `/tmp/goroot` | Patched copy of the Go source |
| `GOPATH` | `/tmp/gopath` | Go workspace for the build |
| `GOCACHE` | `/tmp/gocache` | Go build cache |
| `GOFLAGS` | `-mod=mod` | Allows the build to update module metadata |
| `OO_PS4_TOOLCHAIN` | `$IMG` | Toolchain root expected by OpenOrbis tools |

The script also builds the compile flags:

```text
-target x86_64-pc-freebsd12-elf -isysroot $IMG -isystem $IMG/include -I$IMG/usr/include
```

and exports `PATH="$IMG/bin:/tmp/goroot/bin:$PATH"`.

## Verification scripts

| Script | Variables | Notes |
| --- | --- | --- |
| `patches/verify_netpoll_patch.sh` | `GO_SRC` (default `~/.local/go`) | Uses the image `xfangfang/pacbrew:250221` unconditionally; `PACBREW_IMAGE` is not read. |
| `patches/verify_stat_layout.sh` | none | Mounts `$HOME/.local/go` unconditionally; `GO_SRC` is **not** read. |

If the Go source lives elsewhere, either export `GO_SRC` for the first script or
adjust the mount in `verify_stat_layout.sh`.

## Make targets

```bash
make hello    # ./build/build-hello.sh
make verify   # ./patches/verify_netpoll_patch.sh
make clean    # rm -rf out
```

`make verify` runs only the compile-level netpoll/stat/socket verification, not
`verify_stat_layout.sh`. Run both scripts for full local coverage; see
[Testing](../guides/testing.md).

## Package identity

The package metadata is defined in the final block of `build/inside-hello.sh`:

| Field | Current value | Set by |
| --- | --- | --- |
| `TITLE_ID` | `GHEL00000` | Shell variable `TITLE_ID` |
| `TITLE` | `GoHelloPS4` | `sfo_setentry ... TITLE` |
| `CONTENT_ID` | `IV0001-GHEL00000_00-GHEL000000100000` | `IV0001-${TITLE_ID}_00-${TITLE_ID}0100000` |
| `APP_VER` / `VERSION` | `01.00` | `param.sfo` entries |
| `SYSTEM_VER` | `1020` | `param.sfo` entry |
| `CATEGORY` | `gde` | `param.sfo` entry |
| `FORMAT` | `obs` | `param.sfo` entry |

To rename the application, change both `TITLE_ID` and the `TITLE` entry. The
content ID must keep the `IV0001-<TITLE_ID>_00-<TITLE_ID>0100000` shape used by
`create-gp4`; a Title ID is nine characters. For example:

```bash
TITLE_ID=GMYG00001
CONTENT_ID="IV0001-${TITLE_ID}_00-${TITLE_ID}0100000"
# ... "TITLE Utf8 128 MyGoApp" "TITLE_ID Utf8 12 $TITLE_ID" ...
```

The generated file name follows the content ID, and the console derives the
displayed title from the `TITLE` entry.

## Application log

The log path is a compile-time constant in the C host:

```c
#define LOG "/data/go-ps4.log"
```

Change it in `examples/hello/hello.c` if another file name is required. The
constructor opens the file with `O_TRUNC`, so each launch starts a new log, and
redirects `stdout`/`stderr` to it with `dup2`.

The icon is read from `assets/icon0.png` and copied to
`pkg/sce_sys/icon0.png` by `build/inside-hello.sh`. Replacing the image requires
no other change.

## Runtime environment

The C host passes a single environment variable to the Go runtime:

```c
static char go_env0[] = "GOTRACEBACK=all";
```

`GOTRACEBACK=all` makes panic traces include all goroutines. The runtime is also
given `AT_PAGESZ=16384`, matching the PS4 page size. Both values are part of the
[startup contract](../reference/api.md#startup-contract).
