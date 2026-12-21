// Freestanding libc for the kernels' wasm builds (kernels/build_web.sh): a
// bump allocator and expf.
#include <stdlib.h>

extern unsigned char __heap_base;
static unsigned long heap_top = 0;

// Bump allocator over memory that starts zeroed: free never returns memory,
// which a kernel only does when its scratch grows (a few times, to the
// largest batch).
void *aligned_alloc(size_t alignment, size_t bytes) {
  if (heap_top == 0) heap_top = (unsigned long)&__heap_base;
  heap_top = (heap_top + alignment - 1) & ~(alignment - 1);
  unsigned long p = heap_top;
  heap_top += bytes;
  unsigned long pages = __builtin_wasm_memory_size(0);
  if (heap_top > pages * 65536) {
    unsigned long need = (heap_top - pages * 65536 + 65535) / 65536;
    if (__builtin_wasm_memory_grow(0, need) == (unsigned long)-1) return 0;
  }
  return (void *)p;
}

void *malloc(size_t bytes) { return aligned_alloc(16, bytes); }

// Fresh bump memory is zero (wasm memory starts zeroed, nothing is reused).
void *calloc(size_t count, size_t size) { return malloc(count * size); }

void free(void *p) { (void)p; }

// For the Dart side: buffers it fills (the tokens). mlp_kernel.c has its own.
__attribute__((weak)) void *tk_alloc(int bytes) {
  return malloc((size_t)bytes);
}

// e^x in float32 (Cephes expf: range reduction by ln 2, a degree-6
// polynomial), relative error ~1e-7 on the softmax's x <= 0.
float expf(float x) {
  if (x < -87.0f) return 0.0f;
  if (x > 88.0f) return __builtin_inff();
  float n = __builtin_floorf(x * 1.44269504088896341f + 0.5f);
  float r = x - n * 0.693359375f + n * 2.12194440e-4f;
  float y = 1.9875691500e-4f;
  y = y * r + 1.3981999507e-3f;
  y = y * r + 8.3334519073e-3f;
  y = y * r + 4.1665795894e-2f;
  y = y * r + 1.6666665459e-1f;
  y = y * r + 5.0000001201e-1f;
  y = y * r * r + r + 1.0f;
  union { float f; unsigned u; } scale = {.u = (unsigned)((int)n + 127) << 23};
  return y * scale.f;
}
