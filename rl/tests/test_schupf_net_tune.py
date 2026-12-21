#!/usr/bin/env python3
"""Check the schupf net tuner (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_schupf_net_tune
"""

from __future__ import annotations

import itertools
import json
import tempfile
from pathlib import Path

import torch

from rl.common.qnet import QNetwork
from rl.schupf_calls.schupf_net_train import DECK, INPUTS, SLOTS
from rl.schupf_calls.schupf_net_tune import Played, Tuner, load_played, pass_log_probs, permute_suits

_N = 3000


def test_rows_are_read_by_seat() -> None:
    """The cards are sorted, the passes point into them, the partner's call lands on seat 2."""
    hand = [55, 3, 20, 7]
    row = {"schupf_cf": True, "hands": [hand], "context": [0, 0, 1, 0, 0, 0, 0, 1]}
    row |= {"cands": [[3, 55, 7], [7, 20, 3]], "out": [[100, 1], [-50, 0]]}
    with tempfile.TemporaryDirectory() as d:
        Path(d, "a.jsonl").write_text(json.dumps(row) + "\n", encoding="utf-8")
        data = load_played(f"{d}/*.jsonl")
    assert data.cards.tolist() == [[3, 7, 20, 55]]
    assert data.called.tolist() == [[0.0, 0.0, 1.0, 1.0]]
    assert data.passes.tolist() == [[[0, 3, 1], [1, 2, 0]]]
    assert data.points.tolist() == [[1.0, -0.5]]


def test_the_probabilities_of_all_passes_sum_to_one() -> None:
    """Every ordered pass of a four-card hand, once."""
    every = torch.tensor(list(itertools.permutations(range(4), SLOTS)))[None]
    total = pass_log_probs(torch.randn(1, SLOTS, 4), every).exp().sum()
    assert abs(float(total) - 1) < 1e-5


def test_suits_are_relabelled_alike() -> None:
    """Cards of a suit stay together, ranks and specials stay."""
    cards = torch.tensor([[0, 5, 13, 40, 52, 55]]).repeat(50, 1)
    new = permute_suits(cards)
    assert (new[:, :4] % 13 == cards[:, :4] % 13).all()
    assert (new[:, 0] // 13 == new[:, 1] // 13).all()
    assert (new[:, 0] // 13 != new[:, 2] // 13).all()
    assert (new[:, 4:] == cards[:, 4:]).all()


def test_tuning_finds_the_pass_that_scores() -> None:
    """A Queen or better to the partner scores, in any suit: a random net learns to prefer it, held out."""
    torch.manual_seed(1)
    cards = torch.stack([torch.randperm(DECK)[:14].sort().values for _ in range(_N)])
    passes = torch.stack([torch.stack([torch.randperm(14)[:SLOTS] for _ in range(6)]) for _ in range(_N)])
    ranks = torch.where(cards < 52, cards % 13, 0)
    points = (ranks.gather(1, passes[:, :, 1]) >= 10).float()
    data = Played(cards, torch.zeros(_N, 4), passes, points, torch.ones(_N, 6).bool())
    net = QNetwork(INPUTS, [64], SLOTS * DECK)
    tuner = Tuner(data, net, keep=0.0)
    opt = torch.optim.Adam(net.parameters(), 3e-3)
    for idx in torch.arange(_N - 500).repeat(8).split(250):
        opt.zero_grad()
        tuner.loss(net, idx).backward()
        opt.step()
    with torch.no_grad():
        gain, error, _ = tuner.gain(net, torch.arange(_N - 500, _N))
    assert gain > 20 + 3 * error, gain


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
