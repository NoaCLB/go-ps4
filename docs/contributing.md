# Contributing

## Scope

This repository is a porting kit: compatibility patches for the Go runtime, a
linker script for the Orbis loader, a minimal C host and the build pipeline that
packages them. Contributions should keep it reproducible and narrowly focused on
running Go on the PS4.

## Before changing code

- Read [Architecture overview](architecture/overview.md) and
  [Kernel compatibility](architecture/kernel-compatibility.md) to understand why
  each patch exists.
- Check the rule you are changing against the actual behavior; several
  constraints come from `create-fself` internals, not from documentation.
- Keep changes small and explain which symptom they fix.

## Patch conventions

- Patches are bash scripts with `#!/usr/bin/env bash` and `set -eu`.
- They run against a fresh copy of GOROOT at `/tmp/goroot`; do not write to
  `/go`, which is mounted read-only.
- Every edit must be followed by a check that fails loudly when the expected
  marker is absent. A build must never produce a package from a partially patched
  tree.
- Print the state before and after an edit when it helps review.
- Preserve the order `patch_pipe`, `patch_netpoll`, `patch_netpoll_orbis`
  (which calls `patch_stat`), `patch_socket`.
- Do not weaken a verification to make a build pass. If a check is wrong, fix
  both the check and its documentation.

## Validation requirements

Run the local checks before submitting a change:

```bash
bash patches/verify_netpoll_patch.sh
bash patches/verify_stat_layout.sh
./build/build-hello.sh
```

The first two require Docker and a Go 1.27.x source tree; the third produces the
package. See [Testing](guides/testing.md) for expected output.

Changes that affect the runtime or the ELF layout should also be tested on a
console and the resulting `/data/go-ps4.log` included in the change description.
If console testing is not possible, state it explicitly.

Documentation must be updated in the same change when behavior, configuration or
package identity changes. Obsolete statements must be removed, not left
alongside the new ones.

## Repository hygiene

- Do not commit the Go source tree.
- Do not commit build outputs (`out/`, `.pkg`, `.elf`, `.oelf`, object files).
- Do not commit console logs or core dumps.
- Keep shell scripts and Markdown with LF line endings; `.gitattributes`
  enforces this for the relevant extensions.

## Documentation conventions

- Write in English and use the terminology of the source code (`c-archive`,
  `equeue`, `Title ID`, `LOAD` segment).
- Document only verified behavior. Mark unknown or manually tested areas as such.
- Use relative links between documents and check them before submitting.
- Include commands exactly as they can be run, with placeholders for values that
  are environment-specific.
- Do not claim performance, security or production readiness without evidence.

## Reporting issues

Include:

- the Go source version and the toolchain image tag;
- the exact command that failed and its output;
- whether the failure occurs during patching, compilation, packaging or on the
  console;
- the relevant `/data/go-ps4.log` excerpt for console issues.

Open the issue in the repository where you obtained this code; this document does
not define a separate contact channel.
