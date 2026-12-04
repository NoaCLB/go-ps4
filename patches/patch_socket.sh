#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# PATCH_ORBIS: FreeBSD 9 sockets (PS4).
#
# 1. Go creates its sockets with SOCK_NONBLOCK|SOCK_CLOEXEC; those flags only
#    exist from FreeBSD 10. The PS4 kernel replies EPROTONOSUPPORT:
#    "listen udp4 :0: socket: protocol not supported".
#    Fallback: socket() without flags, then SetNonblock + CloseOnExec.
# 2. accept4() does not exist either (FreeBSD 10+): fall back to accept().
set -eu
[ -d /tmp/goroot ] || cp -a /go /tmp/goroot
cd /tmp/goroot/src

# --- 1. net: socket() without the FreeBSD 10 flags ----------------------
perl -0pi -e 's{//go:build dragonfly \|\| freebsd \|\| linux \|\| netbsd \|\| openbsd}{//go:build dragonfly || linux || netbsd || openbsd}' net/sock_cloexec.go
grep -m1 'go:build' net/sock_cloexec.go

cat > net/sock_cloexec_freebsd9.go <<'EOF'
// PATCH_ORBIS: FreeBSD 9 (PS4) does not accept SOCK_NONBLOCK/SOCK_CLOEXEC.
//go:build freebsd

package net

import (
	"os"
	"syscall"
)

// Wrapper around socket(2) that marks the descriptor non-blocking and
// close-on-exec. On FreeBSD 10+, the flags are passed to the kernel; on
// FreeBSD 9 (PS4), they are applied afterwards with fcntl/ioctl.
func sysSocket(family, sotype, proto int) (int, error) {
	s, err := socketFunc(family, sotype|syscall.SOCK_NONBLOCK|syscall.SOCK_CLOEXEC, proto)
	if err == nil {
		return s, nil
	}
	// FreeBSD 9: the flags are rejected, retry without them.
	s, err = socketFunc(family, sotype, proto)
	if err != nil {
		return -1, os.NewSyscallError("socket", err)
	}
	if err := syscall.SetNonblock(s, true); err != nil {
		syscall.Close(s)
		return -1, os.NewSyscallError("setnonblock", err)
	}
	syscall.CloseOnExec(s)
	return s, nil
}
EOF

# --- 2. syscall: accept4() missing from FreeBSD 9 -----------------------
perl -0pi -e 's{\tnfd, err = accept4\(fd, &rsa, &len, flags\)\n\tif err != nil \{\n\t\treturn\n\t\}\n}{
	nfd, err = accept4(fd, &rsa, &len, flags)
	if err == ENOSYS {
		// PATCH_ORBIS: FreeBSD 9, accept4 missing.
		if nfd, err = accept(fd, &rsa, &len); err == nil {
			if flags&SOCK_NONBLOCK != 0 {
				if e := SetNonblock(nfd, true); e != nil {
					Close(nfd)
					nfd, err = 0, e
				}
			}
			if err == nil && flags&SOCK_CLOEXEC != 0 {
				CloseOnExec(nfd)
			}
		}
	}
	if err != nil {
		return
	}
}s' syscall/syscall_freebsd.go

grep -q 'PATCH_ORBIS: FreeBSD 9, accept4 missing' syscall/syscall_freebsd.go || { echo "FAIL: Accept4 not replaced"; exit 1; }
grep -n -A3 '^func Accept4' syscall/syscall_freebsd.go
echo "sockets: flags applied afterwards + accept4 -> accept"
