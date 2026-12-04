# Kernel compatibility

The PlayStation 4 kernel derives from FreeBSD 9. Go 1.27 targets FreeBSD 12.
The runtime uses system calls and structures that either appeared after FreeBSD 9
or changed layout. This page describes each difference, the observed failure and
the patch that addresses it.

All patches modify a copy of the Go source at `/tmp/goroot`, created from the
read-only `/go` mount. A build always starts from a fresh copy.

## `struct stat` ABI

FreeBSD 12 reorganized `struct stat`. The size and the offset of `st_mode` both
changed:

| Property | FreeBSD 9 (PS4) | FreeBSD 12 / Go `Stat_t` |
| --- | --- | --- |
| `sizeof(struct stat)` | 120 bytes | 224 bytes |
| `st_dev` | `uint32` at 0 | `uint64` at 0 |
| `st_ino` | `uint32` at 4 | `uint64` at 8 |
| `st_mode` | `uint16` at 8 | `uint16` at 24 |
| `st_nlink` | `uint16` at 10 | `uint64` at 16 |
| `st_uid` / `st_gid` | `uint32` at 12 / 16 | wider, later |
| `st_size` | `int64` at 72 | `int64`, later |
| `st_birthtim` | 104 | later |

The kernel's `stat` call succeeds, but Go reads `st_mode` at offset 24, which
contains `st_gid` (often 0). `os.Stat` then reports a regular file where a
directory is expected. `MkdirAll` returns `ENOTDIR` before calling `mkdir`, which
produces the misleading message:

```text
mkdir /data/x: not a directory
```

`patch_stat.sh`:

1. Writes `syscall/stat_orbis.go` with a 120-byte `orbisStat_t` mirroring the
   FreeBSD 9 layout. Two compile-time assertions (`var _ [120 - size]byte` and
   the inverse) make the build fail if the structure changes size.
2. Replaces `Stat`, `Lstat` and `Fstat` so they call the historical syscalls
   `188` (stat), `190` (lstat) and `189` (fstat) instead of `fstatat`.
3. Converts `orbisStat_t` to Go's `Stat_t` field by field in `orbisStatToGo`.

`fstatat` appeared in FreeBSD 10 and is absent on this kernel, which is why
`Stat`/`Lstat` cannot be implemented as `Fstatat(_AT_FDCWD, ...)`.

One subtlety: the SDK's musl-based headers omit `st_lspare`, so `st_birthtim`
lands at offset 100 in C, while the running kernel places it at 104. Both
layouts are 120 bytes and every field used by Go (`mode`, `size`, timestamps)
has the same offset in both. `verify_stat_layout.sh` checks the fields up to
`st_gen`, not `st_birthtim`.

## Sockets

Go creates sockets with `SOCK_NONBLOCK | SOCK_CLOEXEC`. Those flags exist from
FreeBSD 10 and are rejected by the PS4 kernel with `EPROTONOSUPPORT`:

```text
listen udp4 :0: socket: protocol not supported
```

`accept4` also appeared in FreeBSD 10. `patch_socket.sh` makes two changes:

- It removes FreeBSD from the build tags of `net/sock_cloexec.go` and adds
  `net/sock_cloexec_freebsd9.go`. The new `sysSocket` first tries
  `socket()` with both flags, then retries without them and applies
  `SetNonblock` and `CloseOnExec`.
- It rewrites `Accept4` in `syscall/syscall_freebsd.go`: when `accept4` returns
  `ENOSYS`, the wrapper calls `accept`, then re-applies `SOCK_NONBLOCK` and
  `SOCK_CLOEXEC` to the accepted descriptor.

## Pipes

`pipe2` appeared in FreeBSD 10. Without it, the runtime fails early:

```text
runtime: pipe failed with 3
```

Go already ships `nbpipe_pipe.go` (the historical `pipe` plus `fcntl`) for
platforms without `pipe2`. `patch_pipe.sh`:

1. Moves FreeBSD from `nbpipe_pipe2.go` to `nbpipe_pipe.go` by editing the
   `//go:build` lines.
2. Adds `runtime·pipe(SB)` to `sys_freebsd_amd64.s`, calling syscall 42. The
   kernel returns the read descriptor in `AX` and the write descriptor in `DX`.
3. Adds `os_orbis_pipe.go` declaring `pipe()` and a `setNonblock` helper based on
   `fcntl(F_GETFL/F_SETFL)`.

The script checks that FreeBSD left `nbpipe_pipe2.go` and is present in
`nbpipe_pipe.go`.

## Randomness

`getrandom` is absent from the FreeBSD 9 kernel:

```text
fatal error: crypto/rand: failed to read random data: no such process
```

Go has a `/dev/urandom` fallback used by AIX. `patch_netpoll_orbis.sh` removes
FreeBSD from `crypto/internal/sysrand/rand_getrandom.go` and writes
`rand_orbis.go`, whose `read` function calls `urandomRead`.

## kqueue and the network poller

Raw `kqueue`/`kevent` system calls fail:

```text
runtime: kevent failed with 16
```

`EVFILT_USER` is also unsupported by that interface, which breaks the poller's
wakeup mechanism. The PS4 exposes equeues through libkernel imports instead:

| Go poller hook | libkernel import |
| --- | --- |
| `netpollinit` | `sceKernelCreateEqueue` |
| `netpollopen` | `sceKernelAddReadEvent` |
| `netpollclose` | `sceKernelDeleteReadEvent`, `sceKernelDeleteWriteEvent` |
| `netpoll` | `sceKernelWaitEqueue` |
| `netpollBreak` | `sceKernelTriggerUserEvent` |

`patch_netpoll_orbis.sh` replaces `runtime/netpoll_kqueue.go` for FreeBSD with
`netpoll_orbis.go`, adds assembly stubs (`orbis_equeue_amd64.s`) and relies on
`orbis_shim.c` for the C ABI.

### Event structure layout

`OrbisKernelEvent` is layout-compatible with FreeBSD's `struct kevent` and is
32 bytes:

| Field | Offset | Size |
| --- | --- | --- |
| `ident` | 0 | 8 |
| `filter` | 8 | 2 |
| `flags` | 10 | 2 |
| `fflags` | 12 | 4 |
| `data` | 16 | 8 |
| `udata` | 24 | 8 |

`netpoll_orbis.go` asserts both the size (32) and the offset of `udata` (24) at
compile time. A mirror with extra padding reads the `data` field as `udata` and
crashes with a SIGSEGV (`fault address 0xa`).

### `udata` is not preserved for sockets

The kernel does not always return the `udata` pointer for socket events (it does
for pipes). When `udata` is zero, the implementation falls back to a
`[8192]*pollDesc` table indexed by the event's `ident`, which is the file
descriptor.

### Level-triggered equeues

The equeue has no `EV_CLEAR`: a registered write filter fires continuously.
Without mitigation, the poller spins at roughly 237,000 wakeups per second and
pins a CPU core.

The patch therefore adds `netpollarm(pd, mode)` to `runtime/netpoll.go`, called
immediately before `gopark`. The filter is registered only while a goroutine is
waiting and is removed after delivery, emulating edge-triggered behavior:

```go
if waitio || netpollcheckerr(pd, mode) == pollNoError {
    netpollarm(pd, int(mode))
    gopark(netpollblockcommit, ...)
}
```

`netpoll` also disarms the filter before waking a goroutine, so a goroutine that
arms itself again between the two operations does not lose an event.

### Poller diagnostics

`netpoll` counts loop iterations and prints `netpoll rate/s = N` when the rate
exceeds 5,000 per second measured over one second. This is a diagnostic built
into the patched runtime, useful for detecting a filter that is never disarmed.
`netpollopen` also prints the first 40 descriptor registrations and their result.

## Wakeup before the equeue patch

`patch_netpoll.sh` is applied before `patch_netpoll_orbis.sh`. It selects Go's
pipe-based poller wakeup for FreeBSD (`netpoll_kqueue_pipe.go`), which is the
mechanism Go uses on NetBSD/OpenBSD because they lacked `EVFILT_USER`.
`patch_netpoll_orbis.sh` then removes FreeBSD from that file again and disables
`netpoll_kqueue.go`, so the final binary uses the equeue implementation. The
pipeline order matters and is the one used by `build/inside-hello.sh`.

## Patch order

```
patch_pipe.sh
patch_netpoll.sh
patch_netpoll_orbis.sh   (calls patch_stat.sh, handles getrandom)
patch_socket.sh
```

`patch_netpoll_orbis.sh` invokes `patch_stat.sh` itself, which is why `stat` does
not appear as a separate step in the build loop.

Each script:

- prints the build tags or markers before and after the edit;
- exits non-zero when its expected marker is missing, so a Go release that
  changes the source fails the build instead of producing a broken package;
- operates only on `/tmp/goroot`.

## Version sensitivity

The scripts match exact strings from Go 1.27.4:

- `//go:build` lines in `runtime` and `net`;
- the body of `Accept4` in `syscall/syscall_freebsd.go`;
- the `gopark` call in `runtime/netpoll.go`;
- the `Stat`, `Lstat` and `Fstat` wrappers.

A Go upgrade requires re-validating these matches with
[Testing](../guides/testing.md). The scripts are not guaranteed to be idempotent
on an already patched tree; always start from a clean copy.
