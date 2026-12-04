# Testing

The repository verifies the port at three levels: the build refuses to package a
bad ELF, two scripts check patch application and ABI assumptions, and the sample
application is validated manually on the console.

## 1. Build-time checks

`build/inside-hello.sh` runs these checks on the generated files:

| Check | Command | Failure |
| --- | --- | --- |
| Entry point readable | `llvm-readelf -hW hello.oelf` | Build stops |
| First `LOAD` at `vaddr 0` | `llvm-readelf -lW hello.oelf` | `FAIL: first LOAD must be at vaddr 0` |
| Exactly 2 `LOAD` segments | `llvm-readelf -lW hello.oelf` | `FAIL: expected 2 LOAD segments` |
| `DT_INIT_ARRAY` present | `llvm-readelf -dW hello.elf` | `FAIL: DT_INIT_ARRAY missing` |

Successful output:

```text
== local checks (no pkg if any fails) ==
  e_entry=0x...  first LOAD vaddr=0  segments=2
  >>> checks OK
```

The build does not check `0x4000` alignment or segment overlap automatically;
these are covered by the linker script checks in `mklink.sh` and by the
criteria in [Loader and linking](../architecture/loader-and-linking.md#criteria-checked-before-packaging).

## 2. Patch and compile check

```bash
make verify
# or
bash patches/verify_netpoll_patch.sh
```

The script copies `$GO_SRC` (default `~/.local/go`) to `/tmp/goroot` in the
`xfangfang/pacbrew:250221` container, applies `patch_pipe`, `patch_netpoll`,
`patch_netpoll_orbis` and `patch_socket`, then compiles the patched packages:

```bash
GOOS=freebsd GOARCH=amd64 CGO_ENABLED=0 \
    go build ./runtime ./net ./syscall
```

Expected tail:

```text
== compiling runtime + net + syscall ==
  OK
```

What it proves:

- every patch script found its expected markers;
- the patched runtime, `net` and `syscall` packages compile for
  `freebsd/amd64`;
- the `struct stat` translation and the equeue code type-check.

What it does not prove:

- that the code links into a PS4 binary;
- that the ELF layout is valid;
- that the runtime behaves correctly on a console.

The script always uses the image `xfangfang/pacbrew:250221`; `PACBREW_IMAGE` is
not read here.

## 3. ABI layout check

```bash
bash patches/verify_stat_layout.sh
```

The script generates a Go program and a C file with `_Static_assert`s, then runs
both in the pacbrew image:

- Go side: `sizeof(orbisStat_t)` and the offsets of `dev`, `ino`, `mode`,
  `nlink`, `uid`, `gid`, `rdev`, timestamps, `size`, `blocks`, `blksize`,
  `flags` and `gen`.
- C side: the same fields in the PS4 SDK's `struct stat`, plus the 120-byte
  size.

Expected output ends with:

```text
PS4 struct stat: all offsets and size (120) confirmed
```

This script mounts `$HOME/.local/go` unconditionally; it does not read
`GO_SRC`. See [Configuration](../getting-started/configuration.md#verification-scripts).

## 4. Console validation

Console behavior is not automated. A successful run is determined by
`/data/go-ps4.log`, not by the screen:

```text
0. .init_array constructor executed
== Go on PS4 (hello) ==
1. starting Go runtime...
2. Go runtime ready
3. GoAnswer() = 903 (expected 903)
4. GoRuntimeAlive() = 1 (expected 1)
== end ==
```

| Observation | Meaning |
| --- | --- |
| `GoAnswer() = 903` | C → Go call works |
| `GoRuntimeAlive() = 1` | Goroutine and channel work |
| `netpoll rate/s` messages | The poller is spinning; a filter is not armed/disarmed correctly |
| No file | The constructor did not run, or the package did not start; see [Troubleshooting](troubleshooting.md) |

The `CE-34878-0` screen can appear after a successful run on these homebrew
packages. Do not use it as the only failure signal.

## 5. After upgrading Go

1. Update `GO_SRC` to the new source tree.
2. Run `bash patches/verify_netpoll_patch.sh` and fix any patch that no longer
   finds its marker.
3. Run `bash patches/verify_stat_layout.sh`.
4. Build the package and confirm the log on the console.

The patch scripts match Go 1.27.4 source strings. A minor release can change
build tags or function bodies; a build failure at patch time is expected in that
case, not a silent regression.
