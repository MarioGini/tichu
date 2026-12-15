#!/usr/bin/env bash
# Fetch and build the external bots the headless runner can play against
# (`--ai=dave-orr`, `--ai=tichubot`; tool/external/README.md). Their code
# stays outside this repository: pinned checkouts under build/external (or
# $TICHU_EXTERNAL_DIR), built there with our bridges.
#
#   tool/external/setup.sh [dave-orr] [tichubot]   # default: both
#
# Needs git, cargo (dave-orr) and uv (tichubot).
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
dir="${TICHU_EXTERNAL_DIR:-$repo/build/external}"
mkdir -p "$dir"

# The commits the bridges were written against.
DAVE_ORR_COMMIT=9c136e57e6384ca798f49e31d576d4f92c5066f7
TICHUBOT_COMMIT=40d28b863e5c3cc9dd9ced120d2c6f1a76cce9b9

checkout() {  # url commit target
  if [ ! -d "$3/.git" ]; then
    git clone --quiet "$1" "$3"
  fi
  git -C "$3" fetch --quiet origin
  git -C "$3" checkout --quiet "$2"
}

setup_dave_orr() {
  local d="$dir/Tichu-ai"
  checkout https://github.com/dave-orr/Tichu-ai "$DAVE_ORR_COMMIT" "$d"
  cp "$repo/tool/external/dave_orr/tichu_bridge.rs" "$d/examples/tichu_bridge.rs"
  (cd "$d" && cargo build --release --quiet --example tichu_bridge)
  echo "dave-orr: $d/target/release/examples/tichu_bridge"
}

setup_tichubot() {
  local d="$dir/TichuBot"
  checkout https://github.com/yDiffraction/TichuBot "$TICHUBOT_COMMIT" "$d"
  (
    cd "$d"
    [ -x .venv/bin/python ] || uv venv --quiet --python 3.12 .venv
    uv pip install --quiet --python .venv/bin/python \
      --index-strategy unsafe-best-match \
      --extra-index-url https://download.pytorch.org/whl/cpu "torch>=2.6" -e .
    .venv/bin/python -m tichubot.weights ppo_r4_2800
  )
  echo "tichubot: $d"
}

targets=("$@")
[ ${#targets[@]} -gt 0 ] || targets=(dave-orr tichubot)
for t in "${targets[@]}"; do
  case "$t" in
    dave-orr) setup_dave_orr ;;
    tichubot) setup_tichubot ;;
    *) echo "unknown target $t (dave-orr, tichubot)" >&2; exit 2 ;;
  esac
done
