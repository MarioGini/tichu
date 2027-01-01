#!/usr/bin/env python3
"""Write the parity fixture of the deep play net: a tiny random net with a base, inputs, and PyTorch's scores.

rl/.venv/bin/python -m rl.ppo.deep_fixture   # test/fixtures/deep_play_test_net.{safetensors,json}
"""

from __future__ import annotations

import json

import torch

from rl.common.headless_runner import REPO_ROOT
from rl.common.qnet import QNetwork
from rl.ppo.deep_net import POINTS, DeepPlayNet, DeepShape, save_deep_net
from rl.ppo.ppo_data import ROUND_INPUT_COUNT
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, TOTAL_FEATURE_COUNT

FIXTURE = REPO_ROOT / "test" / "fixtures" / "deep_play_test_net.json"
DECISIONS, ACTIONS, ON = 4, 3, 30


def _sparse(shape: tuple[int, int]) -> torch.Tensor:
    """Return random inputs, three in four of them zero, like the real features."""
    return torch.randn(shape) * torch.bernoulli(torch.full(shape, 0.25))


def main() -> None:
    """Write the fixture."""
    torch.manual_seed(5)
    net = DeepPlayNet(DeepShape(12, 20, 2, (8,))).eval()
    for down in net.downs:
        for weights in down.parameters():
            torch.nn.init.normal_(weights, std=0.3)
    base = QNetwork(TOTAL_FEATURE_COUNT, [6]).eval()
    net.base = base
    rows = []
    with torch.no_grad():
        for _ in range(DECISIONS):
            state, actions = _sparse((1, ACTION_OFFSET)), _sparse((ACTIONS, ACTION_FEATURE_COUNT))
            on = torch.randperm(ROUND_INPUT_COUNT)[:ON]
            trunk = net.trunk_of(state, on, torch.zeros(1, dtype=torch.long), bf16=False)
            scores = net.scores(trunk, actions, torch.zeros(ACTIONS, dtype=torch.long))
            scores = (scores + base(torch.cat([state.expand(ACTIONS, -1), actions], 1)).squeeze(-1)) * POINTS
            rows.append(
                {"s": state[0].tolist(), "on": on.tolist(), "a": actions.flatten().tolist(), "points": scores.tolist()}
            )
    save_deep_net(net, FIXTURE.with_suffix(".safetensors"))
    FIXTURE.write_text(json.dumps(rows), encoding="utf-8")
    print(f"wrote {FIXTURE}")


if __name__ == "__main__":
    main()
