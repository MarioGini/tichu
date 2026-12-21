// The few libc functions the kernels use, for their freestanding wasm
// builds (kernels/build_web.sh): kernels/web/libc.c.
#pragma once
#include <stddef.h>
void *aligned_alloc(size_t alignment, size_t bytes);
void *malloc(size_t bytes);
void *calloc(size_t count, size_t size);
void free(void *p);
#define abort() __builtin_trap()
