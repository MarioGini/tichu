// sqrtf is one wasm instruction; expf is in web_kernel/libc.c.
#pragma once
#define INFINITY __builtin_inff()
#define sqrtf __builtin_sqrtf
float expf(float x);
