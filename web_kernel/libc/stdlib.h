// The few libc functions native_kernel/transformer_kernel.c uses, for its
// freestanding wasm build (web_kernel/build.sh): web_kernel/libc.c.
#pragma once
#include <stddef.h>
void *malloc(size_t bytes);
void *calloc(size_t count, size_t size);
void free(void *p);
#define abort() __builtin_trap()
