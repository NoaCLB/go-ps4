/* SPDX-FileCopyrightText: 2026 NoaCLB */
/* SPDX-License-Identifier: MIT */

/* Hello Go on PS4 - minimal C host.
 *
 * The Go runtime does not start by itself: the c-archive contains an
 * .init_array entry that is removed at build time, and this main() calls
 * _rt0_amd64_freebsd_lib() with a valid argc/argv/envp/auxv block.
 *
 * The early() constructor keeps DT_INIT_ARRAY non-empty: the Orbis loader
 * refuses an image without .init_array.
 */
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define LOG "/data/go-ps4.log"

extern void _rt0_amd64_freebsd_lib(long argc, void* argv);
extern int GoAnswer(void);
extern int GoRuntimeAlive(void);

#define AT_NULL   0
#define AT_PAGESZ 6

static char  go_arg0[] = "hello-ps4";
static char  go_env0[] = "GOTRACEBACK=all";
static void* go_argv[8];

static void go_build_argv(void) {
    go_argv[0] = go_arg0;
    go_argv[1] = 0;                  /* end of argv (argc = 1) */
    go_argv[2] = go_env0;            /* envp */
    go_argv[3] = 0;                  /* end of envp */
    go_argv[4] = (void*)AT_PAGESZ;   /* auxv: PS4 page size */
    go_argv[5] = (void*)16384;
    go_argv[6] = (void*)AT_NULL;
    go_argv[7] = 0;
}

static int fd = -1;

static void say(const char* s) {
    if (fd >= 0) { write(fd, s, strlen(s)); write(fd, "\n", 1); fsync(fd); }
}

static void sayf(const char* fmt, ...) {
    char b[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(b, sizeof(b), fmt, ap);
    va_end(ap);
    say(b);
}

__attribute__((constructor)) static void early(void) {
    fd = open(LOG, O_CREAT | O_WRONLY | O_TRUNC, 0777);
    if (fd >= 0) {
        dup2(fd, 1);
        dup2(fd, 2);
        write(fd, "0. .init_array constructor executed\n", 36);
        fsync(fd);
    }
}

int main(void) {
    if (fd < 0) {
        fd = open(LOG, O_CREAT | O_WRONLY | O_APPEND, 0777);
        if (fd < 0) return 1;
    }

    say("== Go on PS4 (hello) ==");
    go_build_argv();
    say("1. starting Go runtime...");
    _rt0_amd64_freebsd_lib(1, go_argv);
    sleep(1);
    say("2. Go runtime ready");

    sayf("3. GoAnswer() = %d (expected 903)", GoAnswer());
    sayf("4. GoRuntimeAlive() = %d (expected 1)", GoRuntimeAlive());

    say("== end ==");
    return 0;
}
