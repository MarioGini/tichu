#!/usr/bin/env python3
"""Check the training on the search's values (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_search_train
"""

from __future__ import annotations

import copy
import json
import math
import tempfile
from pathlib import Path

import numpy as np
import torch

from rl.common.qnet import QNetwork
from rl.play.search_data import CARDS, MOVE_FIELDS, VERSION, SearchRows, load
from rl.play.search_train import batch_of, best_worth, ceiling, gain, loss_of
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, TOTAL_FEATURE_COUNT

NAN = math.nan


def _packed(worth: list[list[float]], *, match: int, moves: int) -> bytes:
    """Return the packed row of a decision whose options are worth ``worth`` (two halves)."""
    n = len(worth[0])
    head = np.array([n, 0, match, 0, 5, 2, moves], np.int32).tobytes()
    played = np.full(CARDS, -1, np.int8).tobytes()
    sequence = (np.arange(moves * MOVE_FIELDS) % 4).astype(np.int8).tobytes()
    sequence += bytes(-len(sequence) % 4)
    state = np.full(ACTION_OFFSET, match, np.float32)
    actions = np.zeros((n, ACTION_FEATURE_COUNT), np.float32)
    actions[:, 0] = np.arange(n)
    floats = np.concatenate([state, actions.ravel(), np.asarray(worth, np.float32).ravel()])
    return head + played + sequence + floats.tobytes()


def _rows(*packed: bytes) -> SearchRows:
    head = {"s": ACTION_OFFSET, "a": ACTION_FEATURE_COUNT, "q": MOVE_FIELDS, "version": VERSION}
    with tempfile.TemporaryDirectory() as td:
        path = Path(td) / "rows.bin"
        path.write_bytes(json.dumps(head).encode() + b"\n" + b"".join(packed))
        return load([path])


def test_reads_rows() -> None:
    """Rows of any number of options and moves come back as written."""
    rows = _rows(_packed([[0, 4], [0, 6]], match=7, moves=3), _packed([[0, 1, NAN], [0, 3, NAN]], match=9, moves=0))
    assert rows.starts.tolist() == [0, 2, 5]
    assert rows.match.tolist() == [0, 1]
    assert rows.s[:, 0].tolist() == [7, 9]
    assert rows.a[:, 0].tolist() == [0, 1, 0, 1, 2]
    assert rows.worth[:4].tolist() == [[0, 0], [4, 6], [0, 0], [1, 3]]
    assert bool(rows.worth[4].isnan().all())
    assert (rows.q[:, :, 0] >= 0).sum(1).tolist() == [3, 0]


def test_best_worth_ignores_moves_not_played() -> None:
    """The highest score among the moves played out counts, whatever the others score."""
    score = torch.tensor([1.0, 2.0, 9.0, 3.0, 1.0])
    worth = torch.tensor([0.0, 5.0, NAN, 0.0, 8.0])
    assert best_worth(score, worth, torch.tensor([0, 0, 0, 1, 1]), 2).tolist() == [5.0, 0.0]


def test_ceiling_scores_by_the_other_half() -> None:
    """A move that is good only in the half that picks it is worth nothing."""
    rows = _rows(_packed([[0, 10], [0, -10]], match=1, moves=0), _packed([[0, 10], [0, 10]], match=2, moves=0))
    assert abs(ceiling(rows, torch.arange(2)).mean - (-5 + 10) / 2) < 1e-5


def test_learns_the_better_move() -> None:
    """The policy moves to the worthier option, and further with less to hold it back."""
    rows = _rows(_packed([[0, NAN, 12], [0, NAN, 8]], match=1, moves=0))
    idx = torch.arange(1)
    torch.manual_seed(0)
    start = QNetwork(TOTAL_FEATURE_COUNT, [])
    with torch.no_grad():
        for p in start.parameters():
            p.mul_(0.01)
    losses = {}
    for stay in (1.0, 100.0):
        net = copy.deepcopy(start)
        opt = torch.optim.Adam(net.parameters(), lr=1e-2)
        for _ in range(100):
            opt.zero_grad()
            loss_of(net, start, batch_of(rows, idx), 5.0, stay).backward()
            opt.step()
        losses[stay] = float(loss_of(net, start, batch_of(rows, idx), 5.0, 0.0).detach())
        assert abs(gain(net, rows, idx).mean - 10) < 1e-4
    assert losses[1.0] < losses[100.0] - 3


def main() -> None:
    """Run the checks."""
    for name, check in list(globals().items()):
        if name.startswith("test_") and callable(check):
            check()
            print(f"ok {name}")


if __name__ == "__main__":
    main()
