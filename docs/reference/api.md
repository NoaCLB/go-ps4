# C/Go API reference

This page documents the boundary between the C host and the Go runtime as it is
implemented in this repository. These interfaces are internal to the port; they
are not part of the public Go runtime API.

## Startup contract

The runtime is started by a single call from C:

```c
extern void _rt0_amd64_freebsd_lib(long argc, void* argv);
```

`_rt0_amd64_freebsd_lib` is the entry point of the `c-archive` produced by
`go build -buildmode=c-archive`. It is globalized with `llvm-objcopy` during the
build so that the C host can reference it.

### Argument block

`argv` must point to a contiguous block laid out as follows:

```text
argv[0] .. argv[argc-1]   argument pointers
argv[argc]                NULL
envp[0] .. envp[n-1]      environment pointers
envp[n]                   NULL
auxv pairs                key, value, key, value, ...
AT_NULL (0), 0            terminator
```

`examples/hello/hello.c` builds it with `argc = 1`:

```c
static char  go_arg0[] = "hello-ps4";
static char  go_env0[] = "GOTRACEBACK=all";
static void* go_argv[8];

static void go_build_argv(void) {
    go_argv[0] = go_arg0;
    go_argv[1] = 0;                  /* end of argv (argc = 1) */
    go_argv[2] = go_env0;            /* envp */
    go_argv[3] = 0;                  /* end of envp */
    go_argv[4] = (void*)AT_PAGESZ;   /* 6 */
    go_argv[5] = (void*)16384;
    go_argv[6] = (void*)AT_NULL;     /* 0 */
    go_argv[7] = 0;
}
```

### Rules

- Call `_rt0_amd64_freebsd_lib` **once**. The runtime starts on its own thread and
  returns control to the C caller; the sample does not call it again.
- Provide a valid, NULL-terminated `envp` and a terminated `auxv`.
- `AT_PAGESZ` must be `16384`, the PS4 page size. The runtime uses it for memory
  management.
- `GOTRACEBACK=all` is recommended: panic traces then include every goroutine.
- Call exported Go functions only after `_rt0` returned.

Failure to satisfy these rules results in a panic in `runtime.sysargs` or a
crash where the `g` pointer is nil. See
[Troubleshooting](../guides/troubleshooting.md#at-runtime-startup).

## Exported Go functions

| Symbol | C signature | Behavior |
| --- | --- | --- |
| `GoAnswer` | `int GoAnswer(void)` | Returns `903`. Proves that control crossed from C into Go and back. |
| `GoRuntimeAlive` | `int GoRuntimeAlive(void)` | Creates an unbuffered channel and a goroutine that sends `1`; returns the received value, `1`. |

Both are declared in `examples/hello/go/main.go`:

```go
//export GoAnswer
func GoAnswer() C.int { return 903 }

//export GoRuntimeAlive
func GoRuntimeAlive() C.int {
    ch := make(chan int)
    go func() { ch <- 1 }()
    return C.int(<-ch)
}
```

### Adding an export

1. Add a function with a `//export` comment directly above its declaration:

   ```go
   //export GoAdd
   func GoAdd(a, b C.int) C.int {
       return a + b
   }
   ```

2. Declare it in the C host:

   ```c
   extern int GoAdd(int a, int b);
   ```

3. Rebuild. The symbol is present in the `c-archive` and resolved at link time.

Exported functions may be called from any thread. Parameter and return types
must be C-compatible (`C.int`, `C.char`, pointers to primitive types). Functions
that block are allowed; the sample blocks in `GoRuntimeAlive` until the channel
send completes.

## Logging helpers (C host)

| Function | Description |
| --- | --- |
| `say(const char* s)` | Writes `s`, a newline and `fsync`s the log descriptor. Does nothing if the descriptor is invalid. |
| `sayf(const char* fmt, ...)` | Formats into a 512-byte buffer with `vsnprintf` and calls `say`. Output longer than 511 bytes is truncated. |
| `early(void)` | `__attribute__((constructor))`: opens the log, duplicates `stdout`/`stderr` onto it and writes the first line. |

`early()` is what keeps `DT_INIT_ARRAY` non-empty for the loader and guarantees
that the log exists before the runtime writes anything.

## Log file

| Property | Value |
| --- | --- |
| Path | `/data/go-ps4.log` (`#define LOG` in `hello.c`) |
| Open flags (startup) | `O_CREAT | O_WRONLY | O_TRUNC`, mode `0777` |
| Open flags (fallback in `main`) | `O_CREAT | O_WRONLY | O_APPEND`, mode `0777` |
| Redirection | `dup2(fd, 1)` and `dup2(fd, 2)` |
| Flush | `fsync` after each `say` |

The runtime's own `stdout`/`stderr` writes (including panic traces) are captured
because they were duplicated onto the log descriptor before `_rt0` was called.

### Format

```text
0. .init_array constructor executed
== Go on PS4 (hello) ==
1. starting Go runtime...
2. Go runtime ready
3. GoAnswer() = 903 (expected 903)
4. GoRuntimeAlive() = 1 (expected 1)
== end ==
```

The text is fixed by `hello.c`; it is not a machine-readable format. The file is
truncated on every launch.

## Equeue shim

`patches/orbis_shim.c` exposes plain C functions with a simple ABI. The Go
runtime cannot use cgo, but it can call these functions from assembly, letting
clang generate the correct PS4 calling sequence.

| Shim function | libkernel import | Notes |
| --- | --- | --- |
| `orbis_shim_create_equeue(eq, name)` | `sceKernelCreateEqueue` | Returns the handle through `eq` on success |
| `orbis_shim_add_read(eq, id, udata)` | `sceKernelAddReadEvent` | Size argument is `0` |
| `orbis_shim_add_write(eq, id, udata)` | `sceKernelAddWriteEvent` | Size argument is `0` |
| `orbis_shim_del_read(eq, id)` | `sceKernelDeleteReadEvent` | |
| `orbis_shim_del_write(eq, id)` | `sceKernelDeleteWriteEvent` | |
| `orbis_shim_wait(eq, ev, n, out, usec)` | `sceKernelWaitEqueue` | Timeout in microseconds, `NULL` for infinite |
| `orbis_shim_trigger(eq, id, data)` | `sceKernelTriggerUserEvent` | Used by the poller wakeup |

All functions return `int32_t`: `0` on success, a negative error code otherwise.
`netpollinit` converts a negative result into `runtime: netpollinit failed`.

### Assembly stubs

`patches/orbis_equeue_amd64.s` is generated by `patch_netpoll_orbis.sh` and
provides the runtime-visible functions:

| Stub | Runtime symbol | Purpose |
| --- | --- | --- |
| `orbisCreateEqueue` | `runtime·orbisCreateEqueue` | Wraps `orbis_shim_create_equeue` |
| `orbisAddReadEvent` | `runtime·orbisAddReadEvent` | Registration for reads |
| `orbisAddWriteEvent` | `runtime·orbisAddWriteEvent` | Registration for writes |
| `orbisDeleteReadEvent` | `runtime·orbisDeleteReadEvent` | Removal |
| `orbisDeleteWriteEvent` | `runtime·orbisDeleteWriteEvent` | Removal |
| `orbisWaitEqueue` | `runtime·orbisWaitEqueue` | Blocking wait |
| `orbisTriggerUserEvent` | `runtime·orbisTriggerUserEvent` | Wakeup |

The stubs are `NOSPLIT` and pass arguments in registers according to the
generated Go declarations. See
[Kernel compatibility](../architecture/kernel-compatibility.md#kqueue-and-the-network-poller).

## Event constants

Declared by `netpoll_orbis.go`:

| Constant | Value |
| --- | --- |
| `oEVFILT_READ` | `-1` |
| `oEVFILT_WRITE` | `-2` |
| `oEVFILT_USER` | `-11` |
| `oEV_ADD` | `0x0001` |
| `oEV_CLEAR` | `0x0020` |

`oEV_CLEAR` is defined for reference; the PS4 equeue does not honor it. The
poller emulates it by disarming filters explicitly.

## Error handling

- libkernel equeue calls return negative error codes. `netpollinit` throws on
  failure; `netpollopen` returns the positive error to the caller; `netpoll`
  returns an empty list and retries on the next loop.
- The C host treats a failed log open in `early()` as non-fatal: `main()`
  retries with `O_APPEND` and returns `1` if that also fails.
- Panics are written to the log through the duplicated descriptors. There is no
  other error channel to the C host.
