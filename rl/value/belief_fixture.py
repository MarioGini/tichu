#!/usr/bin/env python3
"""Write the Dart parity fixture of the belief transformer: a small random net, and rows with PyTorch's outputs.

``test/agents/belief_transformer_test.dart`` checks the Dart port against it, ``hand_dealer_test.dart`` its hand head
against the nats of the rows' true hands.

  rl/.venv/bin/python -m rl.value.belief_fixture --rows=rl/outputs/belief/rows/c00501.npz
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
import torch

from rl.value.belief_transformer import HOLDERS, BeliefTransformer, export_belief, known_holders, load_belief
from rl.value.hand_head import HandHead, add_hands
from rl.value.value_transformer import CARDS

ROWS = 12
FIXTURE = Path("test/fixtures/belief_transformer_test_net")


def write_net() -> tuple[BeliefTransformer, HandHead]:
    """Write a random net with a hand head; return it as read back (in float16), and the head."""
    torch.manual_seed(7)
    net = BeliefTransformer(structure=27, dim=16, layers=2, heads=2)
    head = HandHead(dim=16, hidden=8)
    with torch.no_grad():
        for weights in (*net.parameters(), *head.parameters()):
            weights.normal_(0.0, 0.3)  # well away from the initial zeros, so every weight is checked
    path = FIXTURE.with_suffix(".safetensors")
    export_belief(net, path, {})
    add_hands(path, head, path)
    written = load_belief(path)
    if not isinstance(written, BeliefTransformer):
        msg = "the fixture must be a transformer"
        raise TypeError(msg)
    return written, head


def main() -> None:
    """Write the net and the rows."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--rows", required=True, help="rows of value_data --moves (.npz)")
    data = np.load(p.parse_args().rows)
    # From the first moves of a round to its last.
    length = (data["q"][:, :, 0] >= 0).sum(1)
    pick = np.argsort(length, kind="stable")[np.linspace(0, len(length) - 1, ROWS).astype(int)]
    s, t, q, h = (torch.from_numpy(data[k][pick]) for k in "stqh")
    net, head = write_net()
    with torch.no_grad():
        y = net.tokens(s.float(), t, q)
        out = net.logits(y)
        nats = head(y, out[:, : CARDS * HOLDERS].view(-1, CARDS, HOLDERS), h, known_holders(t)).sum(1)
    cases = [
        {
            "s": s[i].float().tolist(),
            "playedAt": t[i].tolist(),
            "moves": q[i, : int(length[pick[i]])].tolist(),
            "outputs": out[i].tolist(),
            "holders": h[i].tolist(),
            "nats": float(nats[i]),
        }
        for i in range(ROWS)
    ]
    FIXTURE.with_suffix(".json").write_text(json.dumps(cases), encoding="utf-8")


if __name__ == "__main__":
    main()
