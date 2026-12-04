// SPDX-FileCopyrightText: 2026 NoaCLB
// SPDX-License-Identifier: MIT

package main

// #include <stdint.h>
import "C"

// GoAnswer is the minimal call: if this value comes back to C, the Go runtime
// is running and the allocator and C->Go calls work.
//
//export GoAnswer
func GoAnswer() C.int {
	return 903
}

// GoRuntimeAlive creates a goroutine and a channel, and returns 1 if everything
// works. This is the useful test: without a working Go scheduler it never
// returns.
//
//export GoRuntimeAlive
func GoRuntimeAlive() C.int {
	ch := make(chan int)
	go func() { ch <- 1 }()
	return C.int(<-ch)
}

func main() {}
