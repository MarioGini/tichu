#!/usr/bin/env bash
# Builds the kernels for the web app into web/ (served next to the app,
# git-ignored), from the same sources as build_native.sh:
#   web/mlp_kernel_relaxed.wasm  the play net, relaxed SIMD (fused
#                                multiply-add; Chrome 114+)
#   web/mlp_kernel.wasm          the same in plain SIMD128, for browsers
#                                without it (~20 % slower)
#   web/transformer_kernel.wasm  the value / play transformer's encoder
# ($OUT instead of web/). kernels/web/ holds their C library and the checks
# (check_mlp.mjs, check_transformer.mjs), which also time them.
# Needs clang and wasm-ld with the wasm32 target: the newest
# /usr/lib/llvm-*/bin/clang (CI installs the latest LLVM), or $CLANG.
set -euo pipefail
cd "$(dirname "$0")"
out=${OUT:-../web}
mkdir -p "$out"
if [[ -z "${CLANG:-}" ]]; then
  CLANG=$(ls -d /usr/lib/llvm-*/bin/clang 2>/dev/null | sort -V | tail -1)
  CLANG=${CLANG:-clang}
fi
"$CLANG" --version | head -1
# -ffp-contract=off: no fused multiply-adds but the explicit ones, as natively.
flags=(
  --target=wasm32 -O3 -flto -msimd128 -mbulk-memory -nostdlib -ffreestanding
  -ffp-contract=off -std=c11 -Wall -Wextra -isystem web/libc
  -Wl,--no-entry -Wl,--lto-O3 -Wl,-O3 -Wl,--strip-all -Wl,--export=tk_alloc
)
mlp=(
  -Wl,--export=tk_net_new,--export=tk_net_weights,--export=tk_net_bias
  -Wl,--export=tk_set_prefix,--export=tk_score_all
  mlp_kernel.c web/libc.c
)
transformer=(
  -Wl,--export=tf_new,--export=tf_param,--export=tf_encode
  -Wl,--export=tf_set_mode
  transformer_kernel.c web/libc.c
)
"$CLANG" "${flags[@]}" -mrelaxed-simd -o "$out/mlp_kernel_relaxed.wasm" \
  "${mlp[@]}"
"$CLANG" "${flags[@]}" -o "$out/mlp_kernel.wasm" "${mlp[@]}"
"$CLANG" "${flags[@]}" -o "$out/transformer_kernel.wasm" "${transformer[@]}"
ls -l "$out"/mlp_kernel*.wasm "$out"/transformer_kernel.wasm
