"""Self-check of ``play/search_train.py``: ``python -m rl.tests.test_search_train``."""

from __future__ import annotations

import copy
import json
import tempfile
from pathlib import Path

import torch

from rl.common.qnet import QNetwork
from rl.play.search_train import Learner, batch, load, pack
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, TOTAL_FEATURE_COUNT

DECISIONS = 64
GOOD = 20.0


def write_rows(path: Path) -> None:
    """Write decisions of 2 to 4 candidates; the search likes the one with action feature 0 set, 1 is unvalued."""
    with path.open("w", encoding="utf-8") as fh:
        for i in range(DECISIONS):
            count = 2 + i % 3
            good = 0 if i % 2 else count - 1
            row = {
                "s": [float(i == k) for k in range(ACTION_OFFSET)],
                "f": [[float(c == good)] + [0.0] * (ACTION_FEATURE_COUNT - 1) for c in range(count)],
                "q": [None if c == 1 and count > 3 else GOOD * (c == good) for c in range(count)],
                "n": [5] * count,
            }
            fh.write(json.dumps(row) + "\n")


def main() -> None:
    """Pack, load and learn a preference the search always has."""
    torch.manual_seed(0)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "1.jsonl"
        write_rows(path)
        pack(path)
        assert not path.exists()
        data = load([path.with_suffix(".npz")])
    idx = torch.arange(DECISIONS)
    b = batch(data, idx, permute=False)
    assert b.x.shape == (int(data.starts[-1]), TOTAL_FEATURE_COUNT)
    assert int(b.there.sum()) == int(data.starts[-1])
    assert torch.equal(b.q[~b.there].isnan(), torch.ones(int((~b.there).sum()), dtype=torch.bool))

    start = QNetwork(TOTAL_FEATURE_COUNT, [16])
    learner = Learner(data, start, temperature=5.0, keep=0.01)
    net = copy.deepcopy(start).train()
    assert learner.gain(net, idx) == (0.0, 0.0, 0.0)
    opt = torch.optim.Adam(net.parameters(), lr=0.01)
    for _ in range(60):
        opt.zero_grad()
        learner.loss(net, idx).backward()
        opt.step()
    gain, _, changed = learner.gain(net.eval(), idx)
    assert gain > 0
    assert changed > 0
    chosen = batch(data, idx, permute=False)
    best = float((torch.where(chosen.q.isnan(), -torch.inf, chosen.q).amax(1)).mean())
    assert best == GOOD


if __name__ == "__main__":
    main()
