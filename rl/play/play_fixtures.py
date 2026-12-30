#!/usr/bin/env python3
"""Write the Dart fixture ``belief_input_play_net``: a small random play net that carries its belief net.

``test/agents/nn_strategies_test.dart`` reads it.

  rl/.venv/bin/python -m rl.play.play_fixtures
"""

from __future__ import annotations

import tempfile
from pathlib import Path

import torch

from rl.common.qnet import QNetwork, embed_belief, export_safetensors
from rl.schema import STATE_FEATURE_COUNT, TOTAL_FEATURE_COUNT

FIXTURE = Path("test/fixtures/belief_input_play_net.safetensors")


def main() -> None:
    """Write a small MLP play net with belief inputs that carries its (small, random) belief net."""
    torch.manual_seed(21)
    play = QNetwork(TOTAL_FEATURE_COUNT + 56 * 3, [4])
    belief = QNetwork(STATE_FEATURE_COUNT, [4], 56 * 3)
    export_safetensors(play, FIXTURE, target_std=100.0)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "belief.safetensors"
        export_safetensors(belief, path)
        embed_belief(FIXTURE, path)


if __name__ == "__main__":
    main()
