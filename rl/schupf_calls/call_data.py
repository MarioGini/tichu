"""Call-decision rows (Tichu / Grand Tichu) from headless bc-jsonl output."""

from __future__ import annotations

import json
from typing import TYPE_CHECKING, Any

import numpy as np
import torch

from rl.common.oracle import oracle_onehot
from rl.schema import ACTION_OFFSET

if TYPE_CHECKING:
    from pathlib import Path

SCALE = 100.0

RECEIVED = 3 * 56  # one-hot received schupf card from left, partner, right
FEATURES = ACTION_OFFSET + RECEIVED  # = Dart callFeatureCount


def received_onehot(received: list[int] | None) -> list[float]:
    """One-hot the received schupf cards (from left, partner, right)."""
    out = [0.0] * RECEIVED
    for block, slot in enumerate(received or []):
        if slot is not None and slot >= 0:
            out[block * 56 + slot] = 1.0
    return out


def call_input(state: list[float], *, called: bool) -> list[float]:
    """Build [state, flag, flag * state] (Dart ``callNetInput``)."""
    f = 1.0 if called else 0.0
    return state + [f] + [v * f for v in state]


def with_flag(x: torch.Tensor, flag: float) -> torch.Tensor:
    """Return call inputs ``x`` with the call flag set to ``flag``."""
    n = FEATURES
    out = x.clone()
    out[:, n] = flag
    out[:, n + 1 :] = x[:, :n] * flag
    return out


def load_calls(jsonl: Path, kind: str) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (inputs, targets, the heuristic's call, oracle one-hot) of the ``kind`` call rows."""
    rounds: dict[tuple[int, int], tuple[int, int]] = {}
    rows: list[dict[str, Any]] = []
    with jsonl.open("r", encoding="utf-8") as fh:
        for line in fh:
            if '"round_end"' in line:
                r = json.loads(line)
                rounds[int(r["episode"]), int(r["round"])] = (
                    int(r["team_one_round"]),
                    int(r["team_two_round"]),
                )
            elif f'"call":"{kind}"' in line:
                rows.append(json.loads(line))
    xs, ys, heur, orc = [], [], [], []
    for r in rows:
        key = (int(r["episode"]), int(r["round"]))
        if key not in rounds:
            continue
        t1, t2 = rounds[key]
        own, opp = (t1, t2) if int(r["team"]) == 0 else (t2, t1)
        state = r["state_features"]
        if len(state) != ACTION_OFFSET:
            msg = f"state_features len {len(state)} != {ACTION_OFFSET}"
            raise ValueError(msg)
        called = bool(r["called"])
        xs.append(call_input(state + received_onehot(r.get("received")), called=called))
        ys.append((own - opp) / SCALE)
        # The heuristic's own choice: flipped back for explored rows.
        heur.append(called != bool(r.get("explore", False)))
        orc.append(oracle_onehot(r.get("oracle")))
    if not xs:
        msg = f"no '{kind}' call rows with finished rounds in {jsonl}"
        raise ValueError(msg)
    return (
        torch.tensor(xs, dtype=torch.float32),
        torch.tensor(ys, dtype=torch.float32),
        torch.tensor(heur, dtype=torch.bool),
        torch.from_numpy(np.stack(orc)),
    )


def load_counterfactual(jsonl: Path, kind: str) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (features, cf / SCALE, the heuristic's call) of rows with cf = R(call) - R(no call)."""
    xs, cfs, heur = [], [], []
    with jsonl.open("r", encoding="utf-8") as fh:
        for line in fh:
            if f'"call":"{kind}"' not in line or '"cf"' not in line:
                continue
            r = json.loads(line)
            xs.append(r["state_features"] + received_onehot(r.get("received")))
            cfs.append(float(r["cf"]) / SCALE)
            heur.append(bool(r["called"]) != bool(r.get("explore", False)))
    return (
        torch.tensor(xs, dtype=torch.float32),
        torch.tensor(cfs, dtype=torch.float32),
        torch.tensor(heur, dtype=torch.bool),
    )
