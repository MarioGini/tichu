#!/usr/bin/env python3
"""Checks of the play net skeleton (``play_transformer.py``, ``play_train.py``) on synthetic rows."""

from __future__ import annotations

import tempfile
from pathlib import Path

import numpy as np
import torch

from rl.common.qnet import BELIEF_PREFIX, QNetwork, carries_belief, export_safetensors, load_belief_net, load_mlp
from rl.play.play_train import batch, export, load, losses
from rl.play.play_transformer import ACTION_FEATURES, ACTION_TOKENS, PlayTransformer, where_of
from rl.schema import STATE_FEATURE_COUNT, TOTAL_FEATURE_COUNT
from rl.value import value_inputs as vi
from rl.value.value_train import CLASSES
from rl.value.value_transformer import CardTransformer, Layout

LAYOUT = Layout(hands_only=True, context=True, rank_tokens=True)


def rows_file(path: Path, decisions: int, seed: int) -> None:
    """Write ``decisions`` random decisions in the ``play_train`` row format."""
    rng = np.random.default_rng(seed)
    counts = rng.integers(1, 6, decisions)
    starts = np.concatenate([[0], np.cumsum(counts)])
    actions = int(starts[-1])
    s = np.zeros((decisions, vi.SELF.stop), np.float32)
    s[:, vi.HAND] = rng.random((decisions, 56)) < 0.2
    p = rng.dirichlet(np.ones(3), (decisions, 56)).astype(np.float32)
    q = rng.normal(0, 80, actions).astype(np.float32)
    q[rng.random(actions) < 0.3] = np.nan
    np.savez(
        path,
        s=s,
        p=p,
        z=rng.normal(0, 100, decisions).astype(np.float32),
        starts=starts,
        pick=np.array([rng.integers(0, c) for c in counts]),
        w=rng.integers(0, 3, (actions, ACTION_TOKENS)).astype(np.float32) / 4,
        f=rng.random((actions, ACTION_FEATURES)).astype(np.float32),
        q=q,
        n=rng.integers(1, 30, actions),
    )


def test_batch_gathers_each_decisions_actions() -> None:
    """Joined files and a batch keep every decision's own actions, in order."""
    with tempfile.TemporaryDirectory() as d:
        files = [Path(d, f"r{i}.npz") for i in range(2)]
        for i, f in enumerate(files):
            rows_file(f, 7, i)
        rows = load(files)
    idx = torch.tensor([9, 2, 13])
    b = batch(rows, idx)
    at = 0
    for row, i in enumerate(idx.tolist()):
        first, end = int(rows["starts"][i]), int(rows["starts"][i + 1])
        assert torch.equal(b["f"][at : at + end - first], rows["f"][first:end])
        assert (b["owner"][at : at + end - first] == row).all()
        assert int(b["pick_row"][row]) == at + int(rows["pick"][i])
        at += end - first
    assert at == len(b["f"])
    print("ok test_batch_gathers_each_decisions_actions")


def test_where_is_a_location_distribution() -> None:
    """Each card's location is a distribution; with certain beliefs every unplayed card is in a hand."""
    torch.manual_seed(1)
    n = 4
    s = torch.zeros(n, vi.SELF.stop)
    s[:, vi.HAND] = (torch.rand(n, 56) < 0.25).float()
    holder = torch.randint(0, 3, (n, 56))
    p = torch.nn.functional.one_hot(holder, 3).float() * (1 - s[:, vi.HAND]).unsqueeze(-1)
    where = where_of(s, p)
    assert torch.allclose(where.sum(-1), torch.ones(n, 56))
    assert torch.equal(where[:, :, 4], torch.zeros(n, 56))  # every card is in a hand here
    print("ok test_where_is_a_location_distribution")


def test_trains_from_a_value_net() -> None:
    """The trunk loads a value net's weights; a few steps lower the play loss on a fixed batch."""
    torch.manual_seed(2)
    value = CardTransformer(2 * CLASSES, LAYOUT, dim=16, layers=1, heads=2)
    net = PlayTransformer(2 * CLASSES, LAYOUT, dim=16, layers=1, heads=2)
    net.trunk.load_state_dict(value.state_dict())
    with tempfile.TemporaryDirectory() as d:
        rows_file(Path(d, "r.npz"), 16, 3)
        rows = load([Path(d, "r.npz")])
    b = batch(rows, torch.arange(16))
    opt = torch.optim.Adam(net.parameters(), lr=1e-2)
    first = float(losses(net, b, 100.0)[0].detach())
    for _ in range(30):
        play, aux = losses(net, b, 100.0)
        opt.zero_grad()
        (play + 0.5 * aux).backward()
        opt.step()
    last = float(losses(net, b, 100.0)[0].detach())
    assert last < first, (first, last)
    print("ok test_trains_from_a_value_net")


def test_export_carries_the_belief_net() -> None:
    """The exported play net carries the belief net its rows came from, weight for weight."""
    torch.manual_seed(4)
    net = PlayTransformer(2 * CLASSES, LAYOUT, dim=16, layers=1, heads=2)
    belief = QNetwork(STATE_FEATURE_COUNT, [8], 56 * 3)
    with tempfile.TemporaryDirectory() as d:
        path = Path(d, "play.safetensors")
        export(net, {"head": "factored"}, path, belief)
        assert carries_belief(path)
        carried = load_mlp(path, BELIEF_PREFIX)
    for a, b in zip(carried.parameters(), belief.parameters(), strict=True):
        assert torch.equal(a, b)
    # --belief-net must be a belief net: a play net is refused before training.
    with tempfile.TemporaryDirectory() as d:
        play = Path(d, "q.safetensors")
        export_safetensors(QNetwork(TOTAL_FEATURE_COUNT, [4]), play)
        try:
            load_belief_net(play)
        except ValueError:
            pass
        else:
            msg = "a play net loaded as a belief net"
            raise AssertionError(msg)
    print("ok test_export_carries_the_belief_net")


if __name__ == "__main__":
    test_batch_gathers_each_decisions_actions()
    test_where_is_a_location_distribution()
    test_trains_from_a_value_net()
    test_export_carries_the_belief_net()
