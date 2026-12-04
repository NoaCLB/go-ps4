# Development

This guide explains the build pipeline in detail and how to port another Go
program using the same patches.

## Pipeline

`build/build-hello.sh` runs on the host and has one job: validate inputs and run
`build/inside-hello.sh` inside the toolchain image.

```bash
docker run --rm --entrypoint /bin/bash \
    -v "$ROOT:/repo:ro" \
    -v "$OUT:/out" \
    -v "$GO_SRC:/go:ro" \
    "$IMAGE" -lc "REPO=/repo OUT=/out bash /repo/build/inside-hello.sh"
```

`inside-hello.sh` then performs the following steps.

| Step | Action | Implementation |
| --- | --- | --- |
| 1 | Check that `/go/src/runtime/runtime2.go` exists | `[ -f ... ]` |
| 2 | Copy GOROOT to `/tmp/goroot` | `rm -rf /tmp/goroot; cp -a /go /tmp/goroot` |
| 3 | Replace `runtime/cgo/gcc_freebsd_sigaction.c` with a no-op | The SDK's musl headers do not expose `sigaction` as Go expects |
| 4 | Apply `patch_pipe`, `patch_netpoll`, `patch_netpoll_orbis`, `patch_socket` | `bash "$REPO/patches/$p.sh"` |
| 5 | Build the Go module as a `c-archive` | `go build -buildmode=c-archive -o /tmp/hello/libhello.a .` |
| 6 | Expose `_rt0_amd64_freebsd_lib` | `llvm-objcopy --globalize-symbol=...` |
| 7 | Remove the Go `.init_array` entry | `llvm-objcopy --remove-section=.init_array` |
| 8 | Generate the Orbis link script | `bash patches/mklink.sh "$IMG/link.x" /tmp/hello/link.x` |
| 9 | Compile and link the C host and shim | `clang`, then `ld.lld` |
| 10 | Convert to a fake self | `create-fself ... --paid 0x3800000000000035 --authinfo "$AUTH"` |
| 11 | Check ELF criteria | `llvm-readelf` on `hello.oelf` and `hello.elf` |
| 12 | Build the package | `param.sfo`, `create-gp4`, `pkg_build` |

The Go build uses:

```bash
CC="clang $PS4_FLAGS" CGO_ENABLED=1 GOOS=freebsd GOARCH=amd64 \
    go build -buildmode=c-archive -o /tmp/hello/libhello.a .
```

`CGO_ENABLED=1` is required because the module uses `import "C"` for
`//export`. Calls from the runtime to libkernel do not go through cgo: they use
the assembly stubs and `orbis_shim.c`.

The C link is:

```bash
ld.lld -o hello.elf -m elf_x86_64 -pie --eh-frame-hdr --script /tmp/hello/link.x \
    -z norelro -L"$IMG/lib" -L"$IMG/usr/lib" --start-group \
    "$IMG/lib/crt1.o" "$IMG/lib/crti.o" hello.o shim.o libhello.a \
    -lSceLibcInternal -lkernel -lc "$IMG/lib/crtn.o" --end-group
```

- `-lkernel` resolves the `sceKernel*Equeue` imports used by `orbis_shim.c`.
- `-z norelro` avoids RELRO processing that conflicts with the generated layout.
- `hello.oelf` is produced from `hello.elf` by `create-fself`; only the `.oelf`
  is used in the package.

## Applying patches manually

The scripts expect a writable GOROOT at `/tmp/goroot` and are normally run
inside the container:

```bash
docker run --rm -it --entrypoint /bin/bash \
    -v "$PWD:/repo:ro" -v "$HOME/.local/go:/go:ro" \
    xfangfang/pacbrew:250221
```

Inside the container:

```bash
cp -a /go /tmp/goroot
export GOROOT=/tmp/goroot
for p in patch_pipe patch_netpoll patch_netpoll_orbis patch_socket; do
    bash "/repo/patches/$p.sh"
done
```

`patch_netpoll_orbis.sh` calls `patch_stat.sh`; do not add `patch_stat` to the
loop. Each script prints the markers it changed and fails if an expected marker
is missing.

## Porting another program

The `hello` example is the reference integration. To build a different Go
program:

1. **Create the Go module.** Copy `examples/hello/go` and keep
   `-buildmode=c-archive` compatibility. A Go module used as a `c-archive` must
   be `package main` and must define a `func main()`, even if empty.

2. **Export the functions called from C.** Exported functions must be declared
   with `//export Name` and use C-compatible types:

   ```go
   //export GoAdd
   func GoAdd(a, b C.int) C.int {
       return a + b
   }
   ```

3. **Declare the symbols in the C host.**

   ```c
   extern int GoAdd(int a, int b);
   ```

4. **Adapt the C host.** `examples/hello/hello.c` starts the runtime, writes a
   log and calls the exported functions. Keep the startup sequence:
   open the log, build the argument block, call `_rt0` once.

5. **Update the build script.** `build/inside-hello.sh` contains hard-coded
   paths and package fields. At minimum, change:

   | Location | Value |
   | --- | --- |
   | `cd "$REPO/examples/hello/go"` | Your module directory |
   | `-o /tmp/hello/libhello.a` and `/tmp/hello` paths | Your output name |
   | `-I"$REPO/examples/hello"` and `hello.c` | Your host sources |
   | `TITLE_ID`, `CONTENT_ID`, `TITLE` | Your package identity |
   | `create-gp4 -out pkg/hello.gp4` | Your GP4 name (any name works) |

   Create a dedicated script (for example `build/build-myapp.sh` plus
   `build/inside-myapp.sh`) instead of editing the sample in place if you want
   to keep both.

6. **Verify.** Run `make verify` and build the package. See
   [Testing](testing.md).

## Adding libraries

The pacbrew image ships OpenOrbis. Additional PS4 libraries are available as
`ps4-openorbis-*` packages. Mount a directory containing them at `/pkgs` and
install inside the container:

```bash
pacman --noconfirm -U /pkgs/*.tar.gz
```

Then add the corresponding `-l...` flags to the `ld.lld` command. Library
headers must be visible through the existing `-I`/`-isystem` flags, or you must
add include paths to `PS4_FLAGS`.

## Runtime constraints

- Call `_rt0_amd64_freebsd_lib` once. The runtime starts a dedicated thread and
  returns to the C caller; calling it again is not supported by the sample.
- Keep `AT_PAGESZ=16384` and a terminated `AT_NULL` entry in the startup block.
  The runtime uses the page size for memory management.
- Do not use cgo inside the Go runtime's system call path. Export wrappers are
  fine; libkernel access from the runtime is done through
  `patches/orbis_shim.c` and assembly stubs.
- Do not remove the C constructor. The loader requires a non-empty
  `.init_array`, and the constructor redirects the log before `main()`.
- Keep the log file descriptor open. `say()` and `sayf()` write through it;
  `stdout`/`stderr` are duplicated onto it so Go panics are captured.

## Debugging

- `GOTRACEBACK=all` is passed to the runtime in `hello.c`; panics include all
  goroutines.
- The log is truncated at startup (`O_TRUNC`), so each launch has a clean file.
  Call `fsync` after writes, as the sample does.
- The patched poller prints `netpoll rate/s = N` when it exceeds 5,000 loops per
  second, and `orbis open fd=...` for the first 40 descriptor registrations.
  These messages help diagnose a filter that is not disarmed.
- Console crash screens are not reliable indicators; see
  [Troubleshooting](troubleshooting.md).

## Code conventions for build scripts

- `#!/usr/bin/env bash` and `set -eu`.
- Quote all paths.
- Fail loudly when an expected marker is absent; never produce a package from a
  partially patched tree.
- Print the state before and after an edit when it helps review.
- Keep patches idempotence-independent: they always run on a fresh copy.
