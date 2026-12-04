# Loader and linking

The PS4 loader (rtld) and `create-fself` enforce constraints that are not part of
the public OpenOrbis documentation. They were established by reading
`create-fself` (`pkg/oelf/OELFGenProgramHeaders.go`) and by comparing binaries
that boot with binaries that are rejected.

`patches/mklink.sh` generates a linker script that satisfies these constraints
for a Go archive. This page explains the rules and the resulting layout.

## What `create-fself` does

Two rules explain the generated program headers:

```go
relroSection     := elf.Section(".data.rel.ro")
firstDataSection := first ".data*" section that is not ".data.rel.ro"

// RX segment: extended up to .data.rel.ro
if flags == (PF_R|PF_X) && relroSection != nil {
    filesz = relroSection.Offset - off
}

// RW segment: starts at the first data section
if flags == (PF_R|PF_W) {
    off    = firstDataSection.Offset
    vaddr  = firstDataSection.Addr
    filesz = lastDataSection.Offset - firstDataSection.Offset + size
    memsz  = lastDataSection.Addr   - firstDataSection.Addr   + size
             + align(.bss.Size, 16)
}
```

With the original OpenOrbis RW order:

```text
.data.rel.ro | .init_array | .dynamic | .tls | .got | .got.plt |
.data.sce_process_param | .data | .bss
```

the RX segment ends at `.data.rel.ro`, the RW segment starts at
`.data.sce_process_param`, and `.init_array`, `.dynamic`, `.got` and `.got.plt`
fall **between** the two. They end up in no loaded segment at all.

The script comments record two rejected alternatives:

- Moving `.data.sce_process_param` before `.data.rel.ro` makes the segments
  overlap. Measured: RX ends at `0x134060`, RW starts at `0x134000`. The kernel
  creates the process and then abandons it.
- Removing `.data.rel.ro` lets the RX segment shrink from `0x130060` to
  `0x0800f0`, leaving `0xac4ec` bytes of `.rodata`/`pclntab` unmapped.
  `create-fself` drops a pure read-only `PT_LOAD`; the RX extension is what keeps
  that data mapped.

## The working layout

`mklink.sh` replaces the RW block of the OpenOrbis `link.x`:

```text
.data.rel.ro : ALIGN(0x4000) { __data_relro_start = .; }   /* empty, first */
.data.sce_process_param : ALIGN(8) { ... }                  /* same address */
.init_array | .dynamic | .tls | .got | .got.plt |
.data | .bss
```

The `.data.rel.ro` output section is empty and survives because it defines the
`__data_relro_start` symbol. Its address X is aligned to `0x4000`.

Consequences:

- the RX segment is extended to X and still covers the read-only data that
  `create-fself` would otherwise drop;
- the RW segment starts exactly at X, with no gap and no overlap;
- `p_vaddr` is page-aligned, as required by `scan_phdr`;
- `.init_array`, `.dynamic`, `.got`, `.got.plt`, `.data` and `.bss` are all after
  X and therefore inside the kept segment.

`.data.rel.ro` contents are folded into `.data`:

```text
.data : ALIGN(8) {
    KEEP(*(.data.rel.ro .data.rel.ro.*))
    *(.data) *(.noptrdata) *(.go.buildinfo) *(.go.fipsinfo)
    *(.go.module) *(.typelink) *(.itablink) *(.gosymtab)
}
```

## Entry-point rule

The loader jumps to **first segment mapping address + `e_entry`**, not
`base + e_entry`. The first `PT_LOAD` must therefore have `p_vaddr == 0`.

A Go archive brings `.note.go.buildid`, an allocatable section that lld places
before `.text`. It occupies address 0, pushes `.text` to `0x4000`, and is then
dropped by `create-fself`. The loader consequently jumps `0x4000` too far, into
the middle of Go code. Measurement recorded in the script:
`e_entry=0x4020`, first `LOAD` at `0x4000`, observed `rip=0x408020`.

`mklink.sh` discards Go and generic note sections:

```text
/DISCARD/ : {
    *(.note.go.buildid)
    *(.note.*)
}
```

## Criteria checked before packaging

On the `.oelf` produced by `create-fself`:

1. exactly **2** `PT_LOAD` segments;
2. first `LOAD` at `p_vaddr == 0`;
3. every `p_vaddr` a multiple of `0x4000`;
4. no overlap between segments;
5. `DT_INIT_ARRAY` present and non-empty in the input ELF.

`build/inside-hello.sh` verifies 1, 2 and the `DT_INIT_ARRAY` condition with
`llvm-readelf`, and aborts before packaging if one fails. It does **not** check
alignment or overlaps automatically.

## Symptoms of a bad link

| Symptom | Cause |
| --- | --- |
| `rtld ERROR scan_phdr:697: segment #N ... is not page aligned`, then `processSpawn() error: 0x80aa001a` (`CE-41839-5`) | Segment not aligned to `0x4000` |
| Process created, then abandoned; black screen | Overlapping RX/RW segments |
| Immediate crash, zeroed registers, unexpected `rip` | First `LOAD` not at 0, usually because of `.note.go.buildid` |
| `digest_dynamic()=8` | `.init_array` removed or empty |

## How `mklink.sh` is invoked

```bash
bash patches/mklink.sh "$IMG/link.x" /tmp/hello/link.x
```

The script:

1. copies the source `link.x`;
2. replaces the RW block between `.data.rel.ro` and the end of `.bss`;
3. inserts the `DISCARD` rules for note sections;
4. checks that `.note.go.buildid` is discarded, that the RW block was replaced
   and that the conditional `SIZEOF(.data.rel.ro)` alignment is gone;
5. checks the section order `.data.rel.ro < .data.sce_process_param < .init_array`.

Any failed check stops the build with a non-zero exit code.

Related: [Architecture overview](overview.md),
[Troubleshooting](../guides/troubleshooting.md#at-load-time).
