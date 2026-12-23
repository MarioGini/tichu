#!/usr/bin/env python3
"""Check the schupf and call clones: rows from records, inputs, passes, learning (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_clones
"""

from __future__ import annotations

import torch
from torch.nn import functional

from rl.common.qnet import QNetwork
from rl.play.call_actor import CallActor
from rl.play.ppo_data import CALL_FEATURE_COUNT
from rl.schupf_calls.call_clone import Calls, score
from rl.schupf_calls.schupf_clone import INPUTS, OUTPUTS, Passes, agreement, choose, features, loss, round_rows

DEAL = [list(range(seat * 14, seat * 14 + 14)) for seat in range(4)]


def test_rows_know_the_calls_before_the_schupf() -> None:
    """Seat 2 called Grand Tichu and is seat 0's partner, seat 1's right; only the asked AI's seats give rows."""
    record: dict[str, object] = {
        "deal": DEAL,
        "ais": ["tichubot", "tichubot:model=x", "v12", "tichubot"],
        "actions": [[0, "g", 0], [1, "g", 0], [2, "g", 1], [3, "g", 0]]
        + [[s, "s", s * 14, s * 14 + 1, s * 14 + 2] for s in range(4)]
        + [[0, "p", [3], 0], [0, "t"]],
    }
    rows = round_rows(record, "tichubot")
    assert [row[:14] for row in rows] == [DEAL[0], DEAL[1], DEAL[3]]
    assert [row[14:18] for row in rows] == [[0, 0, 1, 0], [0, 1, 0, 0], [0, 0, 0, 1]]
    assert rows[1][18:] == [14, 15, 16]


def test_features_are_those_of_dart() -> None:
    """The hand, the calls, then per rank whether it holds two, three and four of it."""
    hand = torch.tensor([[0, 13, 26, 39, 1, 14, 2, 52, 53, 54, 55, 3, 4, 5]])  # four 2s, two 3s
    x, held = features(hand, torch.tensor([[1.0, 0, 0, 1]]))
    assert x.shape == (1, INPUTS)
    assert int(held.sum()) == 14
    assert x[0, 56:60].tolist() == [1, 0, 0, 1]
    copies = x[0, 60:].view(3, 13)
    assert torch.nonzero(copies).tolist() == [[0, 0], [0, 1], [1, 0], [2, 0]]


def test_each_card_is_passed_once() -> None:
    """The best card goes left; the partner and the right get the best of what is left."""
    z = torch.zeros(1, 3, 56)
    z[0, :, 5] = 9
    z[0, :, 7] = 8
    z[0, :, 9] = 7
    z[0, :, 20] = 99  # not in the hand
    held = torch.zeros(1, 56)
    held[0, [5, 7, 9, 11]] = 1
    assert choose(z, held).tolist() == [[5, 7, 9]]


def test_schupf_net_learns_a_rule() -> None:
    """The lowest cards left and right, the highest slot to the partner."""
    torch.manual_seed(0)
    hand = torch.stack([torch.randperm(56)[:14].sort().values for _ in range(256)])
    p = Passes(hand, torch.zeros(256, 4), torch.stack([hand[:, 0], hand[:, 13], hand[:, 1]], 1))
    net = QNetwork(INPUTS, [64], OUTPUTS)
    opt = torch.optim.Adam(net.parameters(), lr=1e-2)
    for _ in range(150):
        opt.zero_grad()
        loss(net, p).backward()
        opt.step()
    assert agreement(net, p)[2] > 0.9


def test_call_score_reads_the_logits() -> None:
    """A fresh actor calls at a positive margin."""
    margin, called = torch.tensor([1.0, 1.0, -1.0, -1.0]), torch.tensor([1.0, 0.0, 0.0, 0.0])
    calls = Calls(torch.zeros(4, CALL_FEATURE_COUNT).half(), margin, called)
    nll, line = score(CallActor.fresh(2.0), calls)
    assert abs(nll - float(functional.binary_cross_entropy_with_logits(2 * margin, called))) < 1e-6
    assert "same answer 75.00%" in line
    assert "calls 50.00%" in line


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
