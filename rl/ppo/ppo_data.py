"""PPO rows (``build/bin/ppo_rows``, ``lib/headless/ppo_rows_from_records.dart``) as torch tensors.

One row per play decision of a learner seat, in game order: the actor's inputs (state features, every legal
action's features, the drawn action) and the critic's (state features, true holders, calls, who is out first),
with how the round ended.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from typing import TYPE_CHECKING

import numpy as np
import torch

from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET

if TYPE_CHECKING:
    from pathlib import Path

VERSION = 1
HEAD_INTS = 9  # n, chosen, match, round, seat, number, us, them, v
HEAD_BYTES = 8 + 56  # first, double, last, first now, calls x 4, holders x 56
CARDS = 56


@dataclass
class PpoRows:
    """A chunk's decisions; ``a`` holds every decision's actions back to back (``starts``)."""

    s: torch.Tensor  # (D, ACTION_OFFSET) float16 state features
    a: torch.Tensor  # (rows, ACTION_FEATURE_COUNT) float16 action features
    starts: torch.Tensor  # (D + 1,) long
    chosen: torch.Tensor  # (D,) long, index into the decision's actions
    match: torch.Tensor  # (D,) long, unique over the chunk
    round: torch.Tensor  # (D,) long
    seat: torch.Tensor  # (D,) long
    number: torch.Tensor  # (D,) long, the seat's decision number in the round
    z: torch.Tensor  # (D,) float32, us minus them with the call bonuses (points)
    v: torch.Tensor  # (D,) float32, us minus them without them (the critic's label)
    first: torch.Tensor  # (D,) long, relative seat out first at the round's end
    double: torch.Tensor  # (D,) long, 0 us, 1 them, 2 none
    last: torch.Tensor  # (D,) long, relative seat out last, -1 after a double victory
    first_now: torch.Tensor  # (D,) long, relative seat already out first, -1 nobody
    calls: torch.Tensor  # (D, 4) long, self / left / partner / right: 0 none, 1 Tichu, 2 Grand
    h: torch.Tensor  # (D, 56) int8 holders

    @property
    def decisions(self) -> int:
        """Number of decisions."""
        return int(self.starts.numel() - 1)


def _parse(path: Path) -> dict[str, np.ndarray] | None:
    raw = path.read_bytes()
    end = raw.index(b"\n")
    head = json.loads(raw[:end])
    if (head["s"], head["a"], head.get("version")) != (ACTION_OFFSET, ACTION_FEATURE_COUNT, VERSION):
        msg = f"{path}: rows {head}, this trainer reads s={ACTION_OFFSET} a={ACTION_FEATURE_COUNT} v{VERSION}"
        raise SystemExit(msg)
    body = memoryview(raw)[end + 1 :]
    ints, small, states, actions = [], [], [], []
    at = 0
    while at < len(body):
        h = np.frombuffer(body, np.int32, HEAD_INTS, at)
        at += 4 * HEAD_INTS
        small.append(np.frombuffer(body, np.int8, HEAD_BYTES, at))
        at += HEAD_BYTES
        x = np.frombuffer(body, np.float32, ACTION_OFFSET + int(h[0]) * ACTION_FEATURE_COUNT, at)
        at += 4 * x.size
        ints.append(h)
        states.append(x[:ACTION_OFFSET].astype(np.float16))
        actions.append(x[ACTION_OFFSET:].reshape(-1, ACTION_FEATURE_COUNT).astype(np.float16))
    if not ints:
        return None
    return {
        "i": np.stack(ints).astype(np.int64),
        "b": np.stack(small).astype(np.int64),
        "s": np.stack(states),
        "a": np.concatenate(actions),
    }


def load(paths: list[Path]) -> PpoRows:
    """Read and join ``ppo_rows`` files (each file's matches are its own)."""
    parts = [p for p in (_parse(path) for path in paths) if p is not None]
    if not parts:
        msg = f"no rows in {[str(p) for p in paths]}"
        raise SystemExit(msg)
    matches = 0
    for p in parts:
        ids = np.unique(p["i"][:, 2], return_inverse=True)[1]
        p["i"][:, 2] = ids + matches
        matches += int(ids.max()) + 1
    i = torch.from_numpy(np.concatenate([p["i"] for p in parts]))
    b = torch.from_numpy(np.concatenate([p["b"] for p in parts]))
    starts = torch.zeros(len(i) + 1, dtype=torch.long)
    torch.cumsum(i[:, 0], 0, out=starts[1:])
    return PpoRows(
        s=torch.from_numpy(np.concatenate([p["s"] for p in parts])),
        a=torch.from_numpy(np.concatenate([p["a"] for p in parts])),
        starts=starts,
        chosen=i[:, 1].clone(),
        match=i[:, 2].clone(),
        round=i[:, 3].clone(),
        seat=i[:, 4].clone(),
        number=i[:, 5].clone(),
        z=(i[:, 6] - i[:, 7]).float(),
        v=i[:, 8].float(),
        first=b[:, 0].clone(),
        double=b[:, 1].clone(),
        last=b[:, 2].clone(),
        first_now=b[:, 3].clone(),
        calls=b[:, 4:8].clone(),
        h=b[:, 8 : 8 + CARDS].to(torch.int8),
    )
