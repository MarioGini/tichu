"""PPO rows (``build/bin/ppo_rows``, ``lib/headless/ppo_rows_from_records.dart``) as torch tensors.

One row per play decision and per Tichu and Grand Tichu call decision of a learner seat, in game order: the
actor's inputs (a play: state features, every legal action's features, the drawn action; a call: the call
features, the heuristic's margin, whether it called) and the critic's (state features, true holders, calls, who
is out first), with how the round ended.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from typing import TYPE_CHECKING

import numpy as np
import torch

from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET
from rl.schupf_calls.call_data import RECEIVED

if TYPE_CHECKING:
    from collections.abc import Iterator
    from pathlib import Path

VERSION = 2
HEAD_INTS = 10  # kind, n, chosen, match, round, seat, number, us, them, v
HEAD_BYTES = 8 + 56  # first, double, last, first now, calls x 4, holders x 56
CARDS = 56
CALL_FEATURE_COUNT = ACTION_OFFSET + RECEIVED  # Dart callFeatureCount
PLAY, CALL, GRAND = 0, 1, 2  # decision kinds: a play, a Tichu call, a Grand Tichu call


@dataclass
class PpoRows:
    """A chunk's decisions; ``a`` holds every play's actions back to back (``starts``; a call has none)."""

    s: torch.Tensor  # (D, ACTION_OFFSET) float16 state features
    a: torch.Tensor  # (rows, ACTION_FEATURE_COUNT) float16 action features
    starts: torch.Tensor  # (D + 1,) long
    kind: torch.Tensor  # (D,) long, PLAY, CALL or GRAND
    chosen: torch.Tensor  # (D,) long, index into the play's actions; a call: 1 called, 0 not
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
    call_rows: torch.Tensor  # (C,) long, the decisions that are calls (Tichu or Grand Tichu)
    received: torch.Tensor  # (C, RECEIVED) float16, the call features after the state features
    margin: torch.Tensor  # (C,) float32, the heuristic's margin (its strength minus the threshold it calls at)

    @property
    def decisions(self) -> int:
        """Number of decisions."""
        return int(self.starts.numel() - 1)

    @property
    def plays(self) -> torch.Tensor:
        """The decisions that are plays."""
        return torch.nonzero(self.kind == PLAY).squeeze(1)

    def calls_of(self, kind: int) -> torch.Tensor:
        """Return the positions in ``call_rows`` of the calls of ``kind`` (CALL or GRAND)."""
        return torch.nonzero(self.kind[self.call_rows] == kind).squeeze(1)


def _rows(body: memoryview) -> Iterator[tuple[np.ndarray, np.ndarray, np.ndarray]]:
    """Yield each packed row's header ints, header bytes and floats."""
    at = 0
    while at < len(body):
        h = np.frombuffer(body, np.int32, HEAD_INTS, at)
        at += 4 * HEAD_INTS
        b = np.frombuffer(body, np.int8, HEAD_BYTES, at)
        at += HEAD_BYTES
        size = CALL_FEATURE_COUNT + 1 if int(h[0]) != PLAY else ACTION_OFFSET + int(h[1]) * ACTION_FEATURE_COUNT
        x = np.frombuffer(body, np.float32, size, at)
        at += 4 * x.size
        yield h, b, x


def _parse(path: Path) -> dict[str, np.ndarray] | None:
    raw = path.read_bytes()
    end = raw.index(b"\n")
    head = json.loads(raw[:end])
    want = (ACTION_OFFSET, ACTION_FEATURE_COUNT, CALL_FEATURE_COUNT, VERSION)
    if (head["s"], head["a"], head.get("c"), head.get("version")) != want:
        msg = f"{path}: rows {head}, this trainer reads s, a, c, version = {want}"
        raise SystemExit(msg)
    ints, small, states, actions, received, margin = [], [], [], [], [], []
    for h, b, x in _rows(memoryview(raw)[end + 1 :]):
        ints.append(h)
        small.append(b)
        states.append(x[:ACTION_OFFSET].astype(np.float16))
        if int(h[0]) != PLAY:
            received.append(x[ACTION_OFFSET:CALL_FEATURE_COUNT].astype(np.float16))
            margin.append(float(x[CALL_FEATURE_COUNT]))
        else:
            actions.append(x[ACTION_OFFSET:].reshape(-1, ACTION_FEATURE_COUNT).astype(np.float16))
    if not ints:
        return None
    return {
        "i": np.stack(ints).astype(np.int64),
        "b": np.stack(small).astype(np.int64),
        "s": np.stack(states),
        "a": np.concatenate(actions) if actions else np.zeros((0, ACTION_FEATURE_COUNT), np.float16),
        "r": np.stack(received) if received else np.zeros((0, RECEIVED), np.float16),
        "m": np.asarray(margin, np.float32),
    }


def load(paths: list[Path]) -> PpoRows:
    """Read and join ``ppo_rows`` files (each file's matches are its own)."""
    parts = [p for p in (_parse(path) for path in paths) if p is not None]
    if not parts:
        msg = f"no rows in {[str(p) for p in paths]}"
        raise SystemExit(msg)
    matches = 0
    for p in parts:
        ids = np.unique(p["i"][:, 3], return_inverse=True)[1]
        p["i"][:, 3] = ids + matches
        matches += int(ids.max()) + 1
    i = torch.from_numpy(np.concatenate([p["i"] for p in parts]))
    b = torch.from_numpy(np.concatenate([p["b"] for p in parts]))
    kind = i[:, 0].clone()
    starts = torch.zeros(len(i) + 1, dtype=torch.long)
    torch.cumsum(torch.where(kind == PLAY, i[:, 1], 0), 0, out=starts[1:])
    return PpoRows(
        s=torch.from_numpy(np.concatenate([p["s"] for p in parts])),
        a=torch.from_numpy(np.concatenate([p["a"] for p in parts])),
        starts=starts,
        kind=kind,
        chosen=i[:, 2].clone(),
        match=i[:, 3].clone(),
        round=i[:, 4].clone(),
        seat=i[:, 5].clone(),
        number=i[:, 6].clone(),
        z=(i[:, 7] - i[:, 8]).float(),
        v=i[:, 9].float(),
        first=b[:, 0].clone(),
        double=b[:, 1].clone(),
        last=b[:, 2].clone(),
        first_now=b[:, 3].clone(),
        calls=b[:, 4:8].clone(),
        h=b[:, 8 : 8 + CARDS].to(torch.int8),
        call_rows=torch.nonzero(kind != PLAY).squeeze(1),
        received=torch.from_numpy(np.concatenate([p["r"] for p in parts])),
        margin=torch.from_numpy(np.concatenate([p["m"] for p in parts])),
    )
