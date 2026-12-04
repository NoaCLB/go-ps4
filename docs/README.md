# Documentation

This directory documents how Go runs on a jailbroken PlayStation 4, how the
compatibility patches work, and how to build, verify and troubleshoot a
package.

## Start here

| Document | Audience | Contents |
| --- | --- | --- |
| [Installation](getting-started/installation.md) | New users | Host tools, Go source, Docker image, console setup |
| [Quick start](getting-started/quick-start.md) | New users | Build, install and run the `hello` package |
| [Configuration](getting-started/configuration.md) | New users, CI | Environment variables, output paths, package identity |

## Architecture

| Document | Contents |
| --- | --- |
| [Overview](architecture/overview.md) | Components, boot sequence, runtime lifecycle, data flow |
| [Kernel compatibility](architecture/kernel-compatibility.md) | FreeBSD 9 vs FreeBSD 12 differences and each patch's fix |
| [Loader and linking](architecture/loader-and-linking.md) | `create-fself` rules, section layout, entry-point constraints |

## Guides

| Document | Contents |
| --- | --- |
| [Development](guides/development.md) | Build pipeline step by step; porting another Go program |
| [Testing](guides/testing.md) | Build-time checks and the two verification scripts |
| [Troubleshooting](guides/troubleshooting.md) | Error messages mapped to root causes and fixes |

## Reference

| Document | Contents |
| --- | --- |
| [C/Go API](reference/api.md) | `_rt0` startup contract, exported functions, log format |
| [Contributing](contributing.md) | Patch conventions, validation and documentation rules |

## Recommended reading paths

- **Building the sample:** [Installation](getting-started/installation.md) →
  [Quick start](getting-started/quick-start.md).
- **Understanding the port:** [Overview](architecture/overview.md) →
  [Kernel compatibility](architecture/kernel-compatibility.md) →
  [Loader and linking](architecture/loader-and-linking.md).
- **Porting your own program:** [Development](guides/development.md) →
  [C/Go API](reference/api.md) → [Testing](guides/testing.md).
- **Diagnosing a failure:** [Troubleshooting](guides/troubleshooting.md), then
  [Testing](guides/testing.md) to reproduce locally.
