#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# The PS4 kernel does not support EVFILT_USER:
#   runtime: kevent for EVFILT_USER failed with 16
#   fatal error: runtime: kevent failed   (netpoll_kqueue_event.go:33)
#
# Go already has a pipe-based wakeup implementation, used on NetBSD/OpenBSD
# for exactly this reason (NetBSD only has EVFILT_USER since 10.0). Select it
# for freebsd.
set -eu
[ -d /tmp/goroot ] || cp -a /go /tmp/goroot
cd /tmp/goroot/src/runtime

perl -0pi -e 's{//go:build darwin \|\| dragonfly \|\| freebsd}{//go:build darwin || dragonfly}' netpoll_kqueue_event.go
perl -0pi -e 's{//go:build netbsd \|\| openbsd}{//go:build netbsd || openbsd || freebsd}'       netpoll_kqueue_pipe.go

echo "netpoll_kqueue_event.go : $(grep -m1 'go:build' netpoll_kqueue_event.go)"
echo "netpoll_kqueue_pipe.go  : $(grep -m1 'go:build' netpoll_kqueue_pipe.go)"

grep -q 'go:build darwin || dragonfly$'              netpoll_kqueue_event.go || { echo "ERROR: event path not disabled for freebsd"; exit 1; }
grep -q 'go:build netbsd || openbsd || freebsd'      netpoll_kqueue_pipe.go  || { echo "ERROR: pipe path not enabled for freebsd";   exit 1; }
echo "network poller wakeup: switched to the pipe implementation"
