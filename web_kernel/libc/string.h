// memcpy / memset as wasm bulk-memory instructions (-mbulk-memory).
#pragma once
#include <stddef.h>
#define memcpy __builtin_memcpy
#define memset __builtin_memset
