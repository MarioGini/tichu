#!/usr/bin/env bash
# Builds the headless runner's native kernels (mlp_kernel.c: the play net;
# transformer_kernel.c: the transformers' encoder; trunk_kernel.c: a deep
# play net's state part) for this machine's CPU into build/bin/libmlp_kernel.so ($OUT instead).
# The headless runner loads it with --native-kernel=<path>
# (rl/common/headless_runner.py passes it when the file exists).
#
# -ffp-contract=off keeps one multiply and one add per term (no FMA), so
# the play net's scores are bit for bit those of the Dart SIMD scorer. The
# transformer kernel's fast paths use fused multiply-adds through
# intrinsics (AVX-512, AMX), which the flag leaves alone.
set -euo pipefail
cd "$(dirname "$0")/.."
out=${OUT:-build/bin/libmlp_kernel.so}
mkdir -p "$(dirname "$out")"
"${CC:-cc}" -O3 -march=native -ffp-contract=off -fno-fast-math -std=c11 \
  -shared -fPIC -Wall -Wextra -o "$out" kernels/mlp_kernel.c \
  kernels/transformer_kernel.c kernels/trunk_kernel.c -lm
ls -l "$out"
