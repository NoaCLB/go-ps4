#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# Corrected link script for Go on PS4.
#
# Established by READING create-fself (pkg/oelf/OELFGenProgramHeaders.go), not
# by guessing. The two rules that matter:
#
#   relroSection := elf.Section(".data.rel.ro")
#   firstDataSection := first section whose name starts with ".data"
#                       and is not ".data.rel.ro"
#
#   // PT_LOAD for .text: extended up to .data.rel.ro
#   if flags == (PF_R|PF_X) && relroSection != nil {
#       filesz = relroSection.Offset - off
#   }
#   // RW PT_LOAD: starts at firstDataSection
#   if flags == (PF_R|PF_W) {
#       off    = firstDataSection.Offset
#       vaddr  = firstDataSection.Addr
#       filesz = lastDataSection.Offset - firstDataSection.Offset + size
#       memsz  = lastDataSection.Addr   - firstDataSection.Addr   + size
#                + align(.bss.Size, 16)
#   }
#
# Consequences on the original link.x, whose RW order is
#   .data.rel.ro | .init_array | .dynamic | .tls | .got | .got.plt |
#   .data.sce_process_param | .data | .bss
# the RX segment stops at .data.rel.ro and the RW segment starts at
# .data.sce_process_param: .init_array, .dynamic, .got and .got.plt fall
# BETWEEN THE TWO, so into no loaded segment. That is the root cause.
#
# Moving .data.sce_process_param before .data.rel.ro does not work either:
# the RX then extends up to .data.rel.ro, which is AFTER the start of the RW,
# and the two segments OVERLAP (measured: RX ends at 0x134060, RW starts at
# 0x134000). The kernel creates the process then abandons it.
#
# Removing .data.rel.ro does not work either: the RX extension is what
# absorbs the SECOND read-only segment, which create-fself drops
# (PT_LOAD && Flags == PF_R -> continue). Measured: without .data.rel.ro, the RX
# falls back from 0x130060 to 0x0800f0 and 0xac4ec bytes of .rodata / pclntab are
# no longer mapped at all.
#
# Retained fix: keep .data.rel.ro, but EMPTY and aligned to 0x4000, at the head
# of the RW area, with .data.sce_process_param just behind in ALIGN(8). Its
# contents go into .data. The empty section survives thanks to the symbol
# assignment it contains. The result, at the same aligned address X:
#   - RX extended up to X            -> the dropped rodata stays covered
#   - RW starting exactly at X       -> no gap or overlap, and p_vaddr
#                                       aligned, as scan_phdr requires
#   - .init_array, .dynamic, .got, .got.plt, .data, .bss all AFTER X, so
#     inside the kept segment.
set -eu
SRC="${1:?usage: mklink.sh <link.x source> <output>}"
OUT="${2:?}"

NEW=$(cat <<'BLOCK'
	.data.rel.ro : ALIGN(0x4000) {
		__data_relro_start = .;
	}

	.data.sce_process_param : ALIGN(8) {
		KEEP(*(.data.sce_process_param))
	}

	.init_array : ALIGN(8) {
		*(.init_array);
	}

	.dynamic : ALIGN(8) {
		*(.dynamic);
	}

	.tls : ALIGN(8) {
		*(.tdata);
		*(.tbss);
	}

	.got : ALIGN(8) {
		*(.got)
	}

	.got.plt : ALIGN(8) {
		*(.got.plt)
	}

	.data.sce_module_param : ALIGN(8) {
		KEEP(*(.data.sce_module_param))
	}

	.data : ALIGN(8) {
		KEEP(*(.data.rel.ro .data.rel.ro.*))
		*(.data)
		*(.noptrdata)
		*(.go.buildinfo)
		*(.go.fipsinfo)
		*(.go.module)
		*(.typelink)
		*(.itablink)
		*(.gosymtab)
	}

	.bss : {
		*(.bss .bss.*)
		*(.noptrbss)
	}
BLOCK
)

# Replace the whole block, from .data.rel.ro to the end of .bss.
cp "$SRC" "$OUT"
NEW="$NEW" perl -0pi -e 's/\t\.data\.rel\.ro : ALIGN\(0x4000\) \{.*?\n\t\.bss : \{\n\t\t\*\(\.bss \.bss\.\*\)\n\t\}\n/$ENV{NEW}\n/s' "$OUT"

# The Orbis loader jumps to "mapping address of the first segment + e_entry",
# not to "base + e_entry". The first loadable segment must therefore be at
# p_vaddr 0. The Go archive brings .note.go.buildid, an allocatable section that
# lld places as an orphan BEFORE .text: it occupies address 0, pushes .text to
# 0x4000, and create-fself then removes that small segment. The loader then
# jumped 0x4000 too far, into the middle of Go code.
# Measured: e_entry=0x4020, first LOAD at 0x4000 -> observed rip 0x408020.
perl -0pi -e 's{(\t/DISCARD/ : \{\n)}{$1\t\t\*\(\.note\.go\.buildid\)\n\t\t\*\(\.note\.\*\)\n}s' "$OUT"

grep -q 'note\.go\.buildid' "$OUT" || { echo "ERROR: .note.go.buildid not discarded"; exit 1; }
grep -q 'noptrbss' "$OUT"            || { echo "ERROR: RW block not replaced"; exit 1; }
grep -q 'SIZEOF(\.data\.rel\.ro)' "$OUT" && { echo "ERROR: conditional alignment still present"; exit 1; }

# Required order: .data.rel.ro (empty), then .data.sce_process_param, then the rest.
R=$(grep -n '\.data\.rel\.ro : ALIGN'     "$OUT" | head -1 | cut -d: -f1)
P=$(grep -n '\.data\.sce_process_param :' "$OUT" | head -1 | cut -d: -f1)
I=$(grep -n '\.init_array :'              "$OUT" | head -1 | cut -d: -f1)
[ "$R" -lt "$P" ] && [ "$P" -lt "$I" ] || { echo "ERROR: wrong RW block order"; exit 1; }

echo "link script generated: $OUT"
