"""Give a play net the belief net's view of the hidden cards; it plays as before until it is trained.

After the state features it then reads, per card, how likely the left opponent, the partner and the right opponent
hold it (Dart ``BeliefModel.playInputs``). The new inputs start with zero weights, and the file carries the belief
net::

  rl/.venv/bin/python -m rl.ppo.belief_inputs NET.safetensors OUT.safetensors --belief=BELIEF.safetensors
"""

from __future__ import annotations

import argparse
from pathlib import Path

import torch

from rl.common.qnet import (
    BELIEF_MARGINALS,
    QNetwork,
    layer_sizes,
    linear_layers,
    load_qnetwork_from_safetensors,
)
from rl.play.rollout_train import export_play_net
from rl.schema import ACTION_OFFSET


def add_belief_inputs(net: QNetwork) -> QNetwork:
    """Return ``net`` with zero-weight belief inputs between the state and the action."""
    inputs, *hidden, outputs = layer_sizes(net)
    wide = QNetwork(inputs + BELIEF_MARGINALS, hidden, outputs)
    with torch.no_grad():
        for i, (old, new) in enumerate(zip(linear_layers(net), linear_layers(wide), strict=True)):
            new.bias.copy_(old.bias)
            if i > 0:
                new.weight.copy_(old.weight)
                continue
            state, action = old.weight[:, :ACTION_OFFSET], old.weight[:, ACTION_OFFSET:]
            new.weight.copy_(torch.cat([state, state.new_zeros(len(state), BELIEF_MARGINALS), action], 1))
    return wide


def main() -> None:
    """Widen one net file."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("net", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--belief", type=Path, required=True)
    args = p.parse_args()
    net = load_qnetwork_from_safetensors(args.net, torch.device("cpu"))
    args.out.parent.mkdir(parents=True, exist_ok=True)
    export_play_net(add_belief_inputs(net), args.out, 0, args.belief)


if __name__ == "__main__":
    main()
