#!/usr/bin/env python3
"""Check the PPO trainer: row reader, lambda-returns, the critic's call bonuses, log-probabilities (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_ppo
"""

from __future__ import annotations

import json
import tempfile
from pathlib import Path

import numpy as np
import torch

from rl.common.qnet import QNetwork
from rl.ppo.critic import first_out, round_value
from rl.ppo.ppo_data import CARDS, VERSION, load
from rl.ppo.ppo_train import Learner, PpoConfig, lambda_returns, log_probs, update
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, TOTAL_FEATURE_COUNT
from rl.value.value_train import CLASSES
from rl.value.value_transformer import CardTransformer, Layout

# A row's header ints: action count, chosen index, match, round, seat, decision number, our points, theirs and
# the card difference.
Row = tuple[int, int, int, int, int, int, int, int, int]


def _write(path: Path, rows: list[Row]) -> None:
    """Write rows as ppo_rows does: the state filled with the row's index, no calls, nobody out."""
    with path.open("wb") as fh:
        head = {"s": ACTION_OFFSET, "a": ACTION_FEATURE_COUNT, "version": VERSION}
        fh.write(json.dumps(head).encode() + b"\n")
        for i, row in enumerate(rows):
            fh.write(np.asarray(row, "<i4").tobytes())
            fh.write(np.asarray([0, 2, 3, -1, 0, 0, 0, 0], "<i1").tobytes())
            fh.write(np.full(CARDS, -1, "<i1").tobytes())
            fh.write(np.full(ACTION_OFFSET, i, "<f4").tobytes())
            fh.write(np.zeros(row[0] * ACTION_FEATURE_COUNT, "<f4").tobytes())


def test_rows_join_files() -> None:
    """Two files: starts run on, each file's matches are its own, z keeps the call bonuses, v does not."""
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(2, 1, 5, 0, 0, 0, 225, -25, 50), (3, 0, 5, 0, 1, 0, -25, 225, -50)])
        _write(Path(d, "b.bin"), [(4, 3, 5, 0, 2, 0, 100, 0, 100)])
        rows = load(sorted(Path(d).glob("*.bin")))
    assert rows.starts.tolist() == [0, 2, 5, 9]
    assert rows.chosen.tolist() == [1, 0, 3]
    assert rows.match.tolist() == [0, 0, 1]
    assert rows.z.tolist() == [250.0, -250.0, 100.0]
    assert rows.v.tolist() == [50.0, -50.0, 100.0]
    assert rows.s[:, 0].tolist() == [0.0, 1.0, 0.0]
    assert rows.last.tolist() == [3, 3, 3]
    assert rows.first_now.tolist() == [-1, -1, -1]


def test_lambda_returns_follow_each_seat_to_the_result() -> None:
    """Per seat and round, G = (1 - lam) V' + lam G' backwards from the result; seats do not mix."""
    with tempfile.TemporaryDirectory() as d:
        _write(
            Path(d, "a.bin"),
            [
                (2, 0, 0, 0, 0, 0, 100, 0, 0),
                (2, 0, 0, 0, 1, 0, 0, 100, 0),
                (2, 0, 0, 0, 0, 1, 100, 0, 0),
                (2, 0, 0, 0, 0, 2, 100, 0, 0),
            ],
        )
        rows = load([Path(d, "a.bin")])
    v = torch.tensor([10.0, 20.0, 30.0, 40.0])
    g = lambda_returns(rows, v, 0.5)
    last = 100.0
    mid = 0.5 * 40 + 0.5 * last
    assert torch.allclose(g, torch.tensor([0.5 * 30 + 0.5 * mid, -100.0, mid, last]))


def test_round_value_adds_the_calls() -> None:
    """A sure first out by self with a Tichu: +100; by left with a Grand: -200 more; nobody calls: the diff."""
    out = torch.full((1, 2 * CLASSES), -30.0)
    out[0, 2 + 4 * 0 + 1] = 30.0  # self first, left last
    out[0, CLASSES + 2 + 1] = 0.4  # card difference 40 at scale 100
    none = torch.zeros(1, 4, dtype=torch.long)
    nobody = torch.full((1,), -1)
    assert torch.allclose(round_value(out, 100.0, none, nobody), torch.tensor([40.0]), atol=1e-3)
    tichu = torch.tensor([[1, 2, 0, 0]])
    assert torch.allclose(round_value(out, 100.0, tichu, nobody), torch.tensor([40.0 + 100 + 200]), atol=1e-3)
    # Left is already out first: own Tichu fails, left's Grand is made.
    assert torch.allclose(round_value(out, 100.0, tichu, torch.tensor([1])), torch.tensor([40.0 - 100 - 200]))


def test_first_out_splits_double_victories() -> None:
    """A double victory of ours goes to self and partner in proportion to their other first outs."""
    p = torch.zeros(1, CLASSES)
    p[0, 0] = 0.5
    p[0, 2 + 4 * 0 + 1] = 0.3  # self first
    p[0, 2 + 4 * 2 + 1] = 0.1  # partner first
    p[0, 2 + 4 * 1 + 2] = 0.1  # left first
    first = first_out(p)
    assert torch.allclose(first, torch.tensor([[0.3 + 0.375, 0.1, 0.1 + 0.125, 0.0]]))


def test_log_probs_are_a_softmax_of_points_over_temperature() -> None:
    """A net that scores every action alike: log p = -log(actions), entropy = log(actions)."""
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(2, 1, 0, 0, 0, 0, 0, 0, 0), (4, 2, 0, 0, 1, 0, 0, 0, 0)])
        rows = load([Path(d, "a.bin")])
    net = QNetwork(TOTAL_FEATURE_COUNT, [8])
    with torch.no_grad():
        for p in net.parameters():
            p.zero_()
    logp, entropy = log_probs(net, rows, torch.arange(2), 10.0)
    expected = torch.log(torch.tensor([2.0, 4.0]))
    assert torch.allclose(logp, -expected)
    assert torch.allclose(entropy, expected)


def test_update_moves_toward_the_better_action() -> None:
    """Decisions whose drawn action won get more probability after an update."""
    torch.manual_seed(0)
    rows_list: list[Row] = []
    for m in range(64):
        win = m % 2 == 0
        rows_list.append((2, 0 if win else 1, m, 0, 0, 0, 100 if win else 0, 0 if win else 100, 0))
    with tempfile.TemporaryDirectory() as d:
        path = Path(d, "a.bin")
        _write(path, rows_list)
        rows = load([path])
    # Action features: the first action has a 1 in column 0, the second not.
    rows.a[0::2, 0] = 1.0
    actor = QNetwork(TOTAL_FEATURE_COUNT, [8])
    critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=1e-2),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
        scale=100.0,
    )
    first = torch.zeros(rows.decisions, dtype=torch.long)
    with torch.no_grad():
        before = float(log_probs(actor, rows, torch.arange(rows.decisions), 10.0)[0][rows.chosen == first].mean())
    cfg = PpoConfig(epochs=4, batch=16, target_kl=10.0)
    for _ in range(3):
        update(learner, rows, cfg)
    with torch.no_grad():
        after = float(log_probs(actor, rows, torch.arange(rows.decisions), 10.0)[0][rows.chosen == first].mean())
    assert after > before


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
