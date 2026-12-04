/* SPDX-FileCopyrightText: 2026 NoaCLB */
/* SPDX-License-Identifier: MIT */

/* PATCH_ORBIS: C gateway to libkernel equeues.
 *
 * The Go runtime cannot use cgo, but it can call an ordinary C function from
 * assembly. The PS4 prototypes are declared here and exposed as wrappers with a
 * simple ABI: clang emits the correct call sequence (registers, alignment,
 * varargs counter) instead of it being guessed in assembly.
 */
#include <stdint.h>
#include <stddef.h>

typedef uint64_t OrbisKernelEqueue;
typedef uint32_t OrbisKernelUseconds;

int32_t sceKernelCreateEqueue(OrbisKernelEqueue* eq, const char* name);
int32_t sceKernelAddReadEvent(OrbisKernelEqueue eq, int32_t id, size_t sz, void* udata);
int32_t sceKernelAddWriteEvent(OrbisKernelEqueue eq, int32_t id, size_t sz, void* udata);
int32_t sceKernelDeleteReadEvent(OrbisKernelEqueue eq, int32_t id);
int32_t sceKernelDeleteWriteEvent(OrbisKernelEqueue eq, int32_t id);
int32_t sceKernelWaitEqueue(OrbisKernelEqueue eq, void* ev, int32_t n, int32_t* out,
                            OrbisKernelUseconds* usec);
int32_t sceKernelTriggerUserEvent(OrbisKernelEqueue eq, int32_t id, void* data);

int32_t orbis_shim_create_equeue(uint64_t* eq, const char* name) {
    OrbisKernelEqueue h = 0;
    int32_t r = sceKernelCreateEqueue(&h, name);
    if (r == 0) *eq = h;
    return r;
}

int32_t orbis_shim_add_read(uint64_t eq, int32_t id, void* udata) {
    return sceKernelAddReadEvent((OrbisKernelEqueue)eq, id, 0, udata);
}

int32_t orbis_shim_add_write(uint64_t eq, int32_t id, void* udata) {
    return sceKernelAddWriteEvent((OrbisKernelEqueue)eq, id, 0, udata);
}

int32_t orbis_shim_del_read(uint64_t eq, int32_t id) {
    return sceKernelDeleteReadEvent((OrbisKernelEqueue)eq, id);
}

int32_t orbis_shim_del_write(uint64_t eq, int32_t id) {
    return sceKernelDeleteWriteEvent((OrbisKernelEqueue)eq, id);
}

int32_t orbis_shim_wait(uint64_t eq, void* ev, int32_t n, int32_t* out, uint32_t* usec) {
    return sceKernelWaitEqueue((OrbisKernelEqueue)eq, ev, n, out,
                               (OrbisKernelUseconds*)usec);
}

int32_t orbis_shim_trigger(uint64_t eq, int32_t id, void* data) {
    return sceKernelTriggerUserEvent((OrbisKernelEqueue)eq, id, data);
}
