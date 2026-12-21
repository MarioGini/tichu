#!/usr/bin/env python3
"""Check the call tuner (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_call_tune
"""

from __future__ import annotations

import json
import tempfile
from pathlib import Path

import torch

from rl.ppo.call_actor import CallActor
from rl.ppo.call_tune import CallRows, CallTuner, load_call_rows
from rl.ppo.ppo_data import CALL_FEATURE_COUNT
from rl.schema import ACTION_OFFSET

_N = 4000


def test_forbidden_and_unplayed_calls_are_left_out() -> None:
    """Only the kind asked for, with a margin and a played-out value."""
    state = [0.0] * ACTION_OFFSET
    row = {"call": "tichu", "state_features": state, "received": [3, -1, 5], "margin": 0.5, "cf": 250.0}
    rows = [row, row | {"call": "grand"}, {k: v for k, v in row.items() if k != "margin"}]
    rows.append({k: v for k, v in row.items() if k != "cf"})
    with tempfile.TemporaryDirectory() as d:
        text = "\n".join(json.dumps(r, separators=(",", ":")) for r in rows)
        Path(d, "a.jsonl").write_text(text, encoding="utf-8")
        data = load_call_rows(f"{d}/*.jsonl", "tichu")
    assert data.x.shape == (1, CALL_FEATURE_COUNT)
    assert data.x[0].nonzero().flatten().tolist() == [ACTION_OFFSET + 3, ACTION_OFFSET + 2 * 56 + 5]
    assert data.gained.tolist() == [2.5]


def test_tuning_calls_where_calling_pays() -> None:
    """A hand with feature 7 gains by calling, one without loses, whatever the margin says."""
    torch.manual_seed(1)
    x = (torch.rand(_N, CALL_FEATURE_COUNT) < 0.1).float()
    x[:, 7] = (torch.rand(_N) < 0.5).float()
    gained = 2 * x[:, 7] - 1 + torch.randn(_N)
    actor = CallActor.fresh()
    tuner = CallTuner(CallRows(x, torch.zeros(_N) - 0.1, gained), actor, keep=0.01)
    held_out = torch.arange(_N - 1000, _N)
    opt = torch.optim.Adam(actor.parameters(), 3e-3)
    for idx in torch.arange(_N - 1000).repeat(20).split(250):
        opt.zero_grad()
        tuner.loss(actor, idx).backward()
        opt.step()
    with torch.no_grad():
        gain, error, before, after = tuner.gain(actor, held_out)
    assert before == 0
    assert 0.4 < after < 0.6, after
    assert gain > 30 + 3 * error


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
