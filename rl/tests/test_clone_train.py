#!/usr/bin/env python3
"""Check clone_train.py's row reader and likelihood (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_clone_train
"""

from __future__ import annotations

import json
import tempfile
from pathlib import Path

import numpy as np
import torch

from rl.common.qnet import QNetwork
from rl.play.clone_train import Clone, load_rows
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, TOTAL_FEATURE_COUNT


def _write(path: Path, turns: list[tuple[int, int, int]]) -> None:
    """Write (action count, chosen, match) turns as clone_rows does, the state filled with the turn's index."""
    with path.open("wb") as fh:
        fh.write(json.dumps({"s": ACTION_OFFSET, "a": ACTION_FEATURE_COUNT}).encode() + b"\n")
        for i, (n, c, m) in enumerate(turns):
            fh.write(np.asarray([n, c, m], "<i4").tobytes())
            fh.write(np.full(ACTION_OFFSET, i, "<f4").tobytes())
            fh.write(np.arange(n * ACTION_FEATURE_COUNT, dtype="<f4").tobytes())


def test_rows_join_files_and_point_at_the_chosen_action() -> None:
    """Two files: decision starts run on, chosen rows are absolute, each file's matches are its own."""
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(2, 1, 7), (3, 0, 7)])
        _write(Path(d, "b.bin"), [(4, 3, 7)])
        data = load_rows(sorted(Path(d).glob("*.bin")))
    assert data.starts.tolist() == [0, 2, 5, 9]
    assert data.chosen.tolist() == [1, 2, 8]
    assert data.game.tolist() == [0, 0, 1]
    assert data.s[:, 0].tolist() == [0.0, 1.0, 0.0]
    assert data.a.shape == (9, ACTION_FEATURE_COUNT)


def test_nll_is_the_softmax_cross_entropy_of_the_choice() -> None:
    """A net that scores every action alike: nll = log(actions); training lowers it."""
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(2, 1, 0), (4, 2, 1)])
        data = load_rows([Path(d, "a.bin")])
    net = QNetwork(TOTAL_FEATURE_COUNT, [8])
    with torch.no_grad():
        for p in net.parameters():
            p.zero_()
    model = Clone(net).eval()
    idx = torch.arange(2)
    nll, _ = model.nll(data, idx)
    assert torch.allclose(nll, torch.log(torch.tensor([2.0, 4.0])))
    model.train()
    opt = torch.optim.SGD(model.parameters(), lr=1e-3)
    torch.manual_seed(0)
    for p in net.parameters():
        torch.nn.init.normal_(p, std=0.01)
    with torch.no_grad():
        start = float(model.eval().nll(data, idx)[0].sum())
    for _ in range(50):
        opt.zero_grad()
        model.nll(data, idx)[0].sum().backward()
        opt.step()
    with torch.no_grad():
        assert float(model.eval().nll(data, idx)[0].sum()) < start


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
