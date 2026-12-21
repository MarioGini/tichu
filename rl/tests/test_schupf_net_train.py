#!/usr/bin/env python3
"""Check the schupf net trainer (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_schupf_net_train
"""

from __future__ import annotations

import torch

from rl.common.qnet import QNetwork
from rl.schupf_calls.schupf_net_train import DECK, INPUTS, SLOTS, Labels, Trainer, features, picks


def _hands(n: int) -> torch.Tensor:
    return torch.stack([torch.randperm(DECK)[:14].sort().values for _ in range(n)])


def test_features_hold_the_hand_the_calls_and_the_pairs() -> None:
    """Black 2, green 2, red 2 and the Dog: the 2s count as a pair and a triple, not a bomb."""
    x = features(torch.tensor([[0, 13, 26, 53]]), torch.tensor([[0.0, 0.0, 1.0, 0.0]]))
    assert x.shape == (1, INPUTS)
    assert x[0].nonzero().flatten().tolist() == [0, 13, 26, 53, 58, 60, 73]


def test_no_card_is_passed_twice() -> None:
    """The same card is the best for everyone: the later slots take their next best."""
    scores = torch.tensor([3.0, 2.0, 1.0, 0.0]).expand(1, SLOTS, 4)
    assert picks(scores).tolist() == [[0, 1, 2]]


def test_training_learns_an_even_card_for_the_left_opponent() -> None:
    """A taught bot that gives the left opponent its highest card number, odd rank or even, is copied."""
    torch.manual_seed(1)
    cards = _hands(4000)
    order = cards.float() * 2
    data = Labels(cards, torch.zeros(4000, 4), torch.stack([order, -order, order], 1))
    trainer = Trainer(data, 500)
    net = QNetwork(INPUTS, [64], SLOTS * DECK)
    before = trainer.evaluate(net, 0)
    opt = torch.optim.Adam(net.parameters(), 1e-2)
    for idx in trainer.train_idx.repeat(5).split(250):
        opt.zero_grad()
        trainer.loss(net, idx).backward()
        opt.step()
    with torch.no_grad():
        assert trainer.evaluate(net, 1) < min(before, 0.1)


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
