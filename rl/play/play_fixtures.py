#!/usr/bin/env python3
"""Write the Dart fixtures of the play nets (``test/agents/play_transformer_test.dart``, ``bot_config_test.dart``).

A small seeded :class:`PlayTransformer` (exported as ``play_train.py`` does, carrying a small random belief net) and
rows: state features from a value row file, random beliefs and actions, with the values PyTorch computes for them.

  rl/.venv/bin/python -m rl.play.play_fixtures --rows=rl/outputs/value_sf/sf00001.npz --output=test/fixtures
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
import torch

from rl.common.qnet import QNetwork, embed_belief, export_safetensors
from rl.play.play_train import export
from rl.play.play_transformer import ACTION_FEATURES, ACTION_TOKENS, PlayTransformer
from rl.schema import STATE_FEATURE_COUNT, TOTAL_FEATURE_COUNT
from rl.value.value_inputs import SELF
from rl.value.value_train import CLASSES
from rl.value.value_transformer import Layout

ROWS = 8
SCALE = 100.0


def test_net() -> PlayTransformer:
    """A small random play net (seeded; context, factored head), every weight well away from its initial value."""
    torch.manual_seed(11)
    net = PlayTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 16, 2, 2)
    with torch.no_grad():
        for p in net.parameters():
            p.normal_(0.0, 0.3)
    return net.eval()


def belief_input_play_net(out: Path) -> None:
    """Write a small MLP play net with belief inputs that carries its (small, random) belief net."""
    torch.manual_seed(21)
    play = QNetwork(TOTAL_FEATURE_COUNT + 56 * 3, [4])
    belief = QNetwork(STATE_FEATURE_COUNT, [4], 56 * 3)
    path = out / "belief_input_play_net.safetensors"
    export_safetensors(play, path, target_std=100.0)
    embed_belief(path, belief)


def main() -> None:
    """Export the test net and the fixture rows."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--rows", required=True, help="a value row file (value_data.py) for realistic state features")
    p.add_argument("--output", required=True, help="directory")
    args = p.parse_args()
    out = Path(args.output)
    net = test_net()
    torch.manual_seed(12)
    belief = QNetwork(STATE_FEATURE_COUNT, [8], 56 * 3)
    export(net, {"head": "factored", "scale": SCALE}, out / "play_transformer_test_net.safetensors", belief)
    rng = np.random.default_rng(5)
    with np.load(args.rows) as d:
        s = torch.from_numpy(d["s"][:ROWS, : SELF.stop].astype(np.float32))
    beliefs = torch.from_numpy(rng.dirichlet(np.ones(3), (ROWS, 56)).astype(np.float32))
    fixtures = []
    for i in range(ROWS):
        count = 1 + i % 4
        w = torch.from_numpy(rng.integers(0, 3, (count, ACTION_TOKENS)).astype(np.float32) / 4)
        f = torch.from_numpy(rng.random((count, ACTION_FEATURES)).astype(np.float32))
        with torch.no_grad():
            value, q = net(s[i : i + 1], beliefs[i : i + 1], w, f, torch.zeros(count, dtype=torch.long))
        fixtures.append(
            {
                "s": s[i].tolist(),
                "p": beliefs[i].tolist(),
                "w": w.tolist(),
                "f": f.tolist(),
                "values": (q * SCALE).tolist(),
                "value_outputs": value[0].tolist(),
            }
        )
    (out / "play_transformer_test_net.json").write_text(json.dumps(fixtures), encoding="utf-8")
    belief_input_play_net(out)
    print(f"wrote {len(fixtures)} fixture rows to {out}")


if __name__ == "__main__":
    main()
