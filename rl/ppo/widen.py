"""Widen a play net's hidden layers; it plays as before until it is trained.

New units read their inputs with random weights and reach the old units and the output with zero weights::

  rl/.venv/bin/python -m rl.ppo.widen NET.safetensors OUT.safetensors --hidden=1024,512,256
"""

from __future__ import annotations

import argparse
from pathlib import Path

import torch

from rl.common.qnet import QNetwork, layer_sizes, linear_layers, load_qnetwork_from_safetensors
from rl.play.rollout_train import export_play_net


def widen(net: QNetwork, hidden: list[int]) -> QNetwork:
    """Return ``net`` with ``hidden`` units per layer, same outputs.

    Raises:
        ValueError: ``hidden`` has another depth or a narrower layer.

    """
    sizes = layer_sizes(net)
    if len(hidden) != len(sizes) - 2 or any(h < s for h, s in zip(hidden, sizes[1:-1], strict=True)):
        msg = f"cannot widen hidden layers {sizes[1:-1]} to {hidden}"
        raise ValueError(msg)
    wide = QNetwork(sizes[0], hidden, sizes[-1])
    with torch.no_grad():
        for old, new in zip(linear_layers(net), linear_layers(wide), strict=True):
            rows, columns = old.weight.shape
            new.weight[:rows] = 0.0
            new.weight[:rows, :columns] = old.weight
            new.bias[:rows] = old.bias
    return wide


def main() -> None:
    """Widen one net file."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("net", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--hidden", default="1024,512,256")
    p.add_argument("--seed", type=int, default=1)
    args = p.parse_args()
    torch.manual_seed(args.seed)
    net = load_qnetwork_from_safetensors(args.net, torch.device("cpu"))
    args.out.parent.mkdir(parents=True, exist_ok=True)
    export_play_net(widen(net, [int(h) for h in args.hidden.split(",")]), args.out, 0)


if __name__ == "__main__":
    main()
