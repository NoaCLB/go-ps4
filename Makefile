# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# Go on PS4 - shortcuts.
#
#   make hello      : hello example package (GHEL00000)
#   make verify     : patches + runtime/net/syscall compilation
#   make clean

hello:
	./build/build-hello.sh

verify:
	./patches/verify_netpoll_patch.sh

clean:
	rm -rf out

.PHONY: hello verify clean
