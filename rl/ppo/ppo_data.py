"""PPO rows (``build/bin/ppo_rows``, ``lib/headless/ppo_rows_from_records.dart``) as torch tensors.

One row per play decision, per Tichu and Grand Tichu call decision and per pass of a learner seat, in game order: the
actor's inputs (a play: state features, every legal action's features, the drawn action; a call: the call
features, the heuristic's margin, whether it called) and the critic's (state features, true holders, calls, who
is out first), with how the round ended.
"""

from __future__ import annotations

import json
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, fields
from typing import TYPE_CHECKING

import numpy as np
import torch
from torch.nn import functional

from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET
from rl.schupf_calls.call_data import RECEIVED
from rl.schupf_calls.schupf_train import CONTEXT, CONTEXT_SIZE, HAND, SIZE

if TYPE_CHECKING:
    from pathlib import Path

VERSION = 3
HEAD_INTS = 10  # kind, n, chosen, match, round, seat, number, us, them, v
HEAD_BYTES = 8 + 56  # first, double, last, first now, calls x 4, holders x 56
HEAD_WORDS = HEAD_INTS + HEAD_BYTES // 4
PARSERS = 4  # files read at once (numpy releases the GIL)
CARDS = 56
CALL_FEATURE_COUNT = ACTION_OFFSET + RECEIVED  # Dart callFeatureCount
PLAY, CALL, GRAND, SCHUPF = 0, 1, 2, 3  # decision kinds: a play, a Tichu call, a Grand Tichu call, a pass of cards
HAND_CARDS = 14
PASS_HEAD = HAND_CARDS + CONTEXT_SIZE + 1  # a pass's floats before its options: hand slots, context, the rule's index
PASSED = 3  # slots of an option: to left, partner, right


@dataclass
class PpoRows:
    """A chunk's decisions; ``a`` holds every play's actions back to back (``starts``; a call has none)."""

    s: torch.Tensor  # (D, ACTION_OFFSET) float16 state features
    a: torch.Tensor  # (rows, ACTION_FEATURE_COUNT) float16 action features
    starts: torch.Tensor  # (D + 1,) long
    kind: torch.Tensor  # (D,) long, PLAY, CALL, GRAND or SCHUPF
    chosen: torch.Tensor  # (D,) long, index into the play's actions; a call: 1 called, 0 not
    match: torch.Tensor  # (D,) long, unique over the chunk
    round: torch.Tensor  # (D,) long
    seat: torch.Tensor  # (D,) long
    number: torch.Tensor  # (D,) long, the seat's decision number in the round
    us: torch.Tensor  # (D,) float32, the seat's team's points of the round, call bonuses included
    them: torch.Tensor  # (D,) float32, the other team's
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
    pass_rows: torch.Tensor  # (S,) long, the decisions that are passes of cards
    pass_starts: torch.Tensor  # (S + 1,) long, each pass decision's options in ``pass_slots``
    pass_base: torch.Tensor  # (S, SIZE) float16, the schupf features without the passed cards
    pass_slots: torch.Tensor  # (P, 3) int8, every option's slots to left, partner, right
    pass_rule: torch.Tensor  # (S,) long, the option the rule passes
    margin: torch.Tensor  # (C,) float32, the heuristic's margin (its strength minus the threshold it calls at)

    def to(self, device: torch.device) -> PpoRows:
        """Return the rows on ``device``."""
        return PpoRows(**{f.name: getattr(self, f.name).to(device) for f in fields(self)})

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


def _words(path: Path) -> np.ndarray:
    """Return the packed rows of ``path`` as int32 words, after checking its header line."""
    with path.open("rb") as f:
        line = f.readline()
    head = json.loads(line)
    want = (ACTION_OFFSET, ACTION_FEATURE_COUNT, CALL_FEATURE_COUNT, VERSION)
    if (head["s"], head["a"], head.get("c"), head.get("version")) != want:
        msg = f"{path}: rows {head}, this trainer reads s, a, c, version = {want}"
        raise SystemExit(msg)
    return np.fromfile(path, np.int32, offset=len(line))


def _tail(kind: int, n: int) -> int:
    """Return the floats after the state features of a row of ``kind`` with ``n`` actions."""
    if kind == PLAY:
        return n * ACTION_FEATURE_COUNT
    return PASS_HEAD + n * PASSED if kind == SCHUPF else RECEIVED + 1


def _passes(tails: np.ndarray, counts: np.ndarray) -> dict[str, np.ndarray]:
    """Return the pass decisions' columns from their packed ``tails`` (``counts``: each one's options)."""
    n = len(counts)
    lengths = np.stack([np.full(n, PASS_HEAD), counts * PASSED], 1).ravel()
    is_head = np.repeat(np.tile([True, False], n), lengths)
    head = tails[is_head].reshape(n, PASS_HEAD)
    base = np.zeros((n, SIZE), np.float16)
    np.put_along_axis(base, HAND + head[:, :HAND_CARDS].astype(np.int64), 1.0, 1)
    base[:, CONTEXT : CONTEXT + CONTEXT_SIZE] = head[:, HAND_CARDS : HAND_CARDS + CONTEXT_SIZE]
    return {
        "pb": base,
        "ps": tails[~is_head].reshape(-1, PASSED).astype(np.int8),
        "pr": head[:, -1].astype(np.int64),
        "pn": counts.astype(np.int64),
    }


def _parse(path: Path) -> dict[str, np.ndarray] | None:
    """Read one rows file with whole-array operations (a Python loop only finds where each row starts)."""
    words = _words(path)
    ints = memoryview(words)
    tails: list[int] = []  # each row's floats after the state features
    kinds: list[int] = []
    at = 0
    while at < len(ints):
        kind = ints[at]
        tail = _tail(kind, ints[at + 1])
        tails.append(tail)
        kinds.append(kind)
        at += HEAD_WORDS + ACTION_OFFSET + tail
    if not tails:
        return None
    n = len(tails)
    lengths = np.stack([np.full(n, HEAD_WORDS), np.full(n, ACTION_OFFSET), np.asarray(tails)], 1).ravel()

    def part(chosen: np.ndarray, column: int) -> np.ndarray:
        """Return the words of one column (0 header, 1 state, 2 tail) of the ``chosen`` rows."""
        keep = np.zeros((n, 3), np.bool_)
        keep[:, column] = chosen
        return words[np.repeat(keep.ravel(), lengths)]

    every = np.ones(n, np.bool_)
    kind_of = np.asarray(kinds)
    play_rows = kind_of == PLAY
    header = part(every, 0).reshape(n, HEAD_WORDS)
    calls = part((kind_of == CALL) | (kind_of == GRAND), 2).view(np.float32).reshape(-1, RECEIVED + 1)
    return {
        "i": header[:, :HEAD_INTS].astype(np.int64),
        "b": header[:, HEAD_INTS:].copy().view(np.int8).astype(np.int64),
        "s": part(every, 1).view(np.float32).astype(np.float16).reshape(n, ACTION_OFFSET),
        "a": part(play_rows, 2).view(np.float32).astype(np.float16).reshape(-1, ACTION_FEATURE_COUNT),
        "r": calls[:, :RECEIVED].astype(np.float16),
        "m": calls[:, RECEIVED].copy(),
        **_passes(part(kind_of == SCHUPF, 2).view(np.float32), header[kind_of == SCHUPF, 1]),
    }


def load(paths: list[Path]) -> PpoRows:
    """Read and join ``ppo_rows`` files (each file's matches are its own)."""
    with ThreadPoolExecutor(max_workers=PARSERS) as pool:
        parts = [p for p in pool.map(_parse, paths) if p is not None]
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
        us=i[:, 7].float(),
        them=i[:, 8].float(),
        z=(i[:, 7] - i[:, 8]).float(),
        v=i[:, 9].float(),
        first=b[:, 0].clone(),
        double=b[:, 1].clone(),
        last=b[:, 2].clone(),
        first_now=b[:, 3].clone(),
        calls=b[:, 4:8].clone(),
        h=b[:, 8 : 8 + CARDS].to(torch.int8),
        call_rows=torch.nonzero((kind == CALL) | (kind == GRAND)).squeeze(1),
        pass_rows=torch.nonzero(kind == SCHUPF).squeeze(1),
        pass_starts=functional.pad(torch.from_numpy(np.concatenate([p["pn"] for p in parts])).cumsum(0), (1, 0)),
        pass_base=torch.from_numpy(np.concatenate([p["pb"] for p in parts])),
        pass_slots=torch.from_numpy(np.concatenate([p["ps"] for p in parts])),
        pass_rule=torch.from_numpy(np.concatenate([p["pr"] for p in parts])),
        received=torch.from_numpy(np.concatenate([p["r"] for p in parts])),
        margin=torch.from_numpy(np.concatenate([p["m"] for p in parts])),
    )
