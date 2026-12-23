#!/usr/bin/env python3
"""Check belief_train.py's structure labels and heads (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_belief_train
"""

from __future__ import annotations

import copy

import torch

from rl.belief.belief_train import (
    HIGH_CLASSES,
    OUTPUTS,
    STRUCTURE,
    held_out_nll,
    structure_labels,
    structure_loss,
    widen_outputs,
)
from rl.common.qnet import QNetwork


def _slot(colour: int, rank: int) -> int:
    return colour * 13 + rank - 2


def _holders(cards: dict[int, int]) -> torch.Tensor:
    h = torch.full((1, 56), -1, dtype=torch.int8)
    for slot, k in cards.items():
        h[0, slot] = k
    return h


def test_four_of_a_kind_needs_all_four_with_one_seat() -> None:
    """Four sevens with the partner: a bomb; three with the partner and one with the left: none."""
    four, flush, high = structure_labels(_holders({_slot(c, 7): 1 for c in range(4)}))
    assert four.tolist() == [[0.0, 1.0, 0.0]]
    assert flush.tolist() == [[0.0, 0.0, 0.0]]
    assert high.tolist() == [[0, 0, 0]]
    split = {_slot(c, 7): 1 for c in range(3)} | {_slot(3, 7): 0}
    assert structure_labels(_holders(split))[0].tolist() == [[0.0, 0.0, 0.0]]


def test_straight_flush_needs_five_in_a_row_of_one_colour() -> None:
    """10-A of one colour with the right opponent is a straight flush; a gap or a mixed colour is not."""
    run = {_slot(2, r): 2 for r in range(10, 15)}
    assert structure_labels(_holders(run))[1].tolist() == [[0.0, 0.0, 1.0]]
    gap = {_slot(2, r): 2 for r in (9, 10, 11, 13, 14)}
    assert structure_labels(_holders(gap))[1].tolist() == [[0.0, 0.0, 0.0]]
    mixed = {_slot(2, r): 2 for r in range(2, 6)} | {_slot(1, 6): 2}
    assert structure_labels(_holders(mixed))[1].tolist() == [[0.0, 0.0, 0.0]]
    low = {_slot(0, r): 0 for r in range(2, 7)}
    assert structure_labels(_holders(low))[1].tolist() == [[1.0, 0.0, 0.0]]


def test_high_cards_count_aces_phoenix_dragon() -> None:
    """Two Aces and the Dragon with the left, the Phoenix with the partner; the own Ace (-1) counts for nobody."""
    h = _holders({_slot(0, 14): 0, _slot(1, 14): 0, 55: 0, 54: 1, _slot(2, 14): -1, _slot(0, 13): 2})
    assert structure_labels(h)[2].tolist() == [[3, 1, 0]]


def test_widened_net_keeps_the_marginals_and_the_loss_is_finite() -> None:
    """The structure outputs follow the 168 marginals, which stay what they were."""
    torch.manual_seed(1)
    net = QNetwork(10, [8], OUTPUTS)
    narrow = copy.deepcopy(net)  # widen_outputs changes net in place
    x = torch.randn(4, 10)
    before = net(x).detach()
    wide = widen_outputs(net, OUTPUTS + STRUCTURE)
    out = wide(x).detach()
    assert out.shape == (4, OUTPUTS + STRUCTURE)
    assert torch.allclose(out[:, :OUTPUTS], before)
    assert torch.equal(out[:, OUTPUTS:], torch.zeros(4, STRUCTURE))
    h = torch.randint(-1, 3, (4, 56), dtype=torch.int8)
    bce, ce, se = structure_loss(out, h)
    assert torch.isclose(bce, torch.tensor(4 * 6 * 0.6931), atol=1e-2)
    assert torch.isclose(ce, torch.tensor(4 * 3 * float(torch.log(torch.tensor(float(HIGH_CLASSES))))), atol=1e-2)
    assert float(se) >= 0
    with torch.no_grad():
        assert held_out_nll(wide(x), h) == held_out_nll(narrow(x), h)


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
