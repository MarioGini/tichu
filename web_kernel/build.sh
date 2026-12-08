#!/usr/bin/env bash
# Builds the web's kernels into web/ (served next to the app, git-ignored):
#   web/mlp_kernel_relaxed.wasm  play net (mlp_kernel.c), relaxed SIMD
#                                (fused multiply-add; Chrome 114+)
#   web/mlp_kernel.wasm          the same in plain SIMD128, for browsers
#                                without it
#   web/transformer_kernel.wasm  the value / play transformer's encoder
#                                (../native_kernel/transformer_kernel.c: its
#                                portable path, auto-vectorized to SIMD128,
#                                with libc.c and libc/ as its C library)
# ($OUT instead of web/). Check and time them: web_kernel/check.mjs.
# Needs clang and wasm-ld with the wasm32 target: the newest
# /usr/lib/llvm-*/bin/clang (CI installs the latest LLVM), or $CLANG.
#
# Flags measured in V8 (us per scoring of the v10 net): -O3 2.80,
# + LTO 2.43, + relaxed SIMD 2.32; wasm-opt -O3 on top gained nothing.
set -euo pipefail
cd "$(dirname "$0")"
out=${OUT:-../web}
mkdir -p "$out"
if [[ -z "${CLANG:-}" ]]; then
  CLANG=$(ls -d /usr/lib/llvm-*/bin/clang 2>/dev/null | sort -V | tail -1)
  CLANG=${CLANG:-clang}
fi
"$CLANG" --version | head -1
flags=(
  --target=wasm32 -O3 -flto -msimd128 -nostdlib -ffreestanding
  -Wl,--no-entry -Wl,--export=__heap_base -Wl,--lto-O3 -Wl,-O3
  -Wl,--strip-all
)
"$CLANG" "${flags[@]}" -mrelaxed-simd -o "$out/mlp_kernel_relaxed.wasm" \
  mlp_kernel.c
"$CLANG" "${flags[@]}" -o "$out/mlp_kernel.wasm" mlp_kernel.c
# -ffp-contract=off: no fused multiply-adds, as natively (build.sh) and in
# the Dart encoder; relaxed SIMD would then change nothing, so one build.
tf_flags=(
  "${flags[@]}" -mbulk-memory -ffp-contract=off -std=c11 -Wall -Wextra
  -isystem libc -Wl,--export=tf_new,--export=tf_param,--export=tf_encode
  -Wl,--export=tf_set_mode
)
"$CLANG" "${tf_flags[@]}" -o "$out/transformer_kernel.wasm" \
  ../native_kernel/transformer_kernel.c libc.c
ls -l "$out"/mlp_kernel*.wasm "$out"/transformer_kernel.wasm
