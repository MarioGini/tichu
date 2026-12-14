#!/usr/bin/env bash
# Large self-play run for the value and belief nets (rl/THEORY.md step 1):
# the shipped bot (v10 + schupf v5, net only, no exploration: the bots of
# the search rollouts) plays, and only the replayable game records are
# kept (deal + every action of every round). Value and belief rows come
# from them later without running a net:
#   rl/.venv/bin/python rl/value_data.py --records='<out>/records/*.games.jsonl.xz' ...
#
#   rl/selfplay_records.sh <out-dir> <first-chunk> <last-chunk> [parallel=8]
#
# One chunk = 1000 matches -> <out>/records/cNNNNN.games.jsonl.xz (~2 MB).
# Restart-safe: finished chunks are skipped, a failed chunk leaves no file
# and is logged (FAILED) with its stderr in <out>/logs/. Uses
# $TICHU_HEADLESS (default build/bin/headless_run, a copy of the runner, so
# rebuilding build/bin/headless does not touch a running run; replace it
# with mv to upgrade between chunks) and the native kernel when built.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$1
FIRST=$2
LAST=$3
PAR=${4:-8}
BIN=${TICHU_HEADLESS:-build/bin/headless_run}
# The passes: schupf v5 by default; SCHUPF_ARGS=--schupf-rule for the
# shipped rule schupf (belief v2's data).
SCHUPF_ARGS=${SCHUPF_ARGS:---schupf-net=assets/bots/tichu_schupf_v5.safetensors --schupf-extended}
KERNEL=build/bin/libmlp_kernel.so
mkdir -p "$OUT/records" "$OUT/logs"
export OUT BIN KERNEL SCHUPF_ARGS

chunk() {
  local c
  c=$(printf '%05d' "$1")
  local rec=$OUT/records/c$c.games.jsonl.xz
  [ -f "$rec" ] && return 0
  local kernel=()
  [ -f "$KERNEL" ] && kernel=(--native-kernel="$KERNEL")
  local t0=$SECONDS
  if "$BIN" --seed=$((2000000 + 10#$c)) --episodes=1000 --target-score=1000 \
      --format=records --epsilon=0 \
      --nn-policy=assets/bots/tichu_q_v10.safetensors \
      $SCHUPF_ARGS \
      "${kernel[@]}" --output=/dev/stdout 2> "$OUT/logs/c$c.err" \
      | xz -T1 -6 > "$rec.tmp"; then
    mv "$rec.tmp" "$rec"
    rm -f "$OUT/logs/c$c.err"
    echo "$(date '+%F %T') chunk $c done ($((SECONDS - t0)) s)"
  else
    rm -f "$rec.tmp"
    echo "$(date '+%F %T') chunk $c FAILED (see $OUT/logs/c$c.err)"
  fi
}
export -f chunk

seq "$FIRST" "$LAST" | xargs -P "$PAR" -I{} bash -c 'chunk {}'
echo "$(date '+%F %T') run $FIRST-$LAST finished: $(ls "$OUT/records" | grep -c '\.xz$') chunks on disk"
