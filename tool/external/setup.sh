#!/usr/bin/env bash
# Fetch and build the external bots the headless runner can play against
# (`--ai=NAME` with the names below; tool/external/README.md). Their code
# stays outside this repository: pinned checkouts under build/external (or
# $TICHU_EXTERNAL_DIR), built there with our bridges.
#
#   tool/external/setup.sh [dave-orr] [tichubot] [rumoschilling] [tate-kwon94]   # default: all
#
# Needs git, cargo (dave-orr), uv (tichubot, rumoschilling) and node (tate-kwon94).
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
dir="${TICHU_EXTERNAL_DIR:-$repo/build/external}"
mkdir -p "$dir"

# The commits the bridges were written against.
DAVE_ORR_COMMIT=664e4bac018e18d1a8f86993e9f1ec4119fa9dbb
TICHUBOT_COMMIT=40d28b863e5c3cc9dd9ced120d2c6f1a76cce9b9
RUMOSCHILLING_COMMIT=72a37ca080a5fd912e9818d6b9b93147a65a82e9
RUMOSCHILLING_MODEL_SHA256=064bb71dac7b472d01481cdda189326560df4d5e2c27f503327a4a2db2b9850b
TATE_KWON94_COMMIT=154c3edb3551e9069a7f00b045ac96d7d679b1e2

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

setup_rumoschilling() {
  local d="$dir/rumoschilling" model=checkpoints/tichubot-best.pt
  checkout https://github.com/rumoschilling/tichubot "$RUMOSCHILLING_COMMIT" "$d"
  (
    cd "$d"
    [ -x .venv/bin/python ] || uv venv --quiet --python 3.12 .venv
    # Only what playing needs, without its training packages.
    uv pip install --quiet --python .venv/bin/python \
      --index-strategy unsafe-best-match \
      --extra-index-url https://download.pytorch.org/whl/cpu "torch>=2.6" numpy
    uv pip install --quiet --python .venv/bin/python --no-deps -e .
    mkdir -p checkpoints
    [ -f "$model" ] || curl -fsSL -o "$model" \
      https://github.com/rumoschilling/tichubot/releases/latest/download/tichubot-best.pt
    echo "$RUMOSCHILLING_MODEL_SHA256  $model" | sha256sum --check --quiet
  )
  echo "rumoschilling: $d"
}

setup_tate_kwon94() {
  local d="$dir/tate-kwon94"
  checkout https://github.com/Tate-kwon94/tichu "$TATE_KWON94_COMMIT" "$d"
  echo "tate-kwon94: $d"
}

targets=("$@")
[ ${#targets[@]} -gt 0 ] || targets=(dave-orr tichubot rumoschilling tate-kwon94)
for t in "${targets[@]}"; do
  case "$t" in
    dave-orr) setup_dave_orr ;;
    tichubot) setup_tichubot ;;
    rumoschilling) setup_rumoschilling ;;
    tate-kwon94) setup_tate_kwon94 ;;
    *) echo "unknown target $t (dave-orr, tichubot, rumoschilling, tate-kwon94)" >&2; exit 2 ;;
  esac
done
