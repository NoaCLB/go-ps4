# Installation

This page prepares a host machine and a console for building Go packages for the
PS4. It does not modify the host's Go installation: the source tree is mounted
read-only into a container and patched inside the container.

## Host requirements

| Requirement | Details |
| --- | --- |
| Operating system | Linux or macOS with Docker; Windows 10/11 with WSL 2 and Docker Desktop integration |
| Shell | `bash` (the build scripts use `set -eu`, arrays and here-documents) |
| Docker | Ability to run `xfangfang/pacbrew:250221` |
| Go source | A full Go 1.27.x source tree, including `src/runtime` |
| Network | Needed on first build to pull the image and download the Go source tarball |

The build scripts are not PowerShell scripts. On Windows, run every command from
a WSL shell, not from `cmd.exe` or PowerShell.

## 1. Install the Go source tree

Download a Go 1.27 source release. The binary-only distribution is not
sufficient because the build patches files under `src/`.

```bash
curl -LO https://go.dev/dl/go1.27.4.src.tar.gz
mkdir -p ~/.local
tar -C ~/.local -xzf go1.27.4.src.tar.gz
```

This creates `~/.local/go`, which is the default value of `GO_SRC`. Verify the
layout:

```bash
test -f ~/.local/go/src/runtime/runtime2.go && echo "Go source OK"
```

The build exits early if `$GO_SRC/src/runtime/runtime2.go` is missing.

## 2. Provide Docker

The build uses the public image `xfangfang/pacbrew:250221`, which bundles
OpenOrbis, clang/LLVM and the packaging tools. It is pulled automatically when
absent:

```bash
docker image inspect xfangfang/pacbrew:250221 >/dev/null 2>&1 \
  || docker pull xfangfang/pacbrew:250221
```

The build mounts three paths into the container:

| Host path | Container path | Access | Purpose |
| --- | --- | --- | --- |
| Repository root | `/repo` | read-only | Patches, examples and build scripts |
| `$GO_SRC` | `/go` | read-only | Go source to copy and patch |
| Output directory | `/out` | read-write | Generated `.pkg` |

The host Go tree is never modified; `build/inside-hello.sh` copies it to
`/tmp/goroot` before applying patches.

## 3. Prepare the console

| Requirement | Details |
| --- | --- |
| Firmware | Jailbroken PS4 running GoldHEN (tested with 2.4b18.2) |
| FTP | Enabled on the console (port 2121 in the tested setup) |
| Package installer | Available under *Debug Settings → Game → Package Installer* |

The repository does not include an FTP client. Any FTP client can copy the
package to `/data/pkg/`, which the tested workflow uses as a staging directory.
The package installer is the supported installation path.

Menu labels vary with the console's system language. The paths above are the
English labels; the tested console uses the French equivalents.

## 4. Verify the host setup

From the repository root:

```bash
command -v docker
test -f "${GO_SRC:-$HOME/.local/go}/src/runtime/runtime2.go" && echo "source OK"
```

Then build the sample once to confirm the image and toolchain work:

```bash
./build/build-hello.sh /tmp/go-ps4-out
ls -lh /tmp/go-ps4-out/*.pkg
```

Continue with [Quick start](quick-start.md) to install and run the package.

## Windows and WSL notes

- Run the build from WSL: `wsl -e bash ./build/build-hello.sh`.
- `GO_SRC` must be a Linux path inside WSL (for example
  `/home/<user>/go-src/go`), not a `C:\...` path. The Docker daemon cannot mount
  a Windows path into the Linux container through this script.
- Keep shell scripts with LF line endings. The repository's
  [`.gitattributes`](../../.gitattributes) enforces LF for `*.sh`.

## Common setup errors

| Message | Cause | Fix |
| --- | --- | --- |
| `docker is required` | `docker` is not in `PATH` | Install Docker or fix `PATH` inside WSL |
| `Go source not found in ...` | `GO_SRC` points to a binary distribution or a wrong path | Point `GO_SRC` at an extracted Go source tree |
| `ERROR: Go source not found under /go` | The mount is empty or points to the wrong directory | Check `GO_SRC`; the directory must contain `src/runtime` |
| `permission denied` while running a script | Script not executable | Run it with `bash build/build-hello.sh` |

Next: [Quick start](quick-start.md).
