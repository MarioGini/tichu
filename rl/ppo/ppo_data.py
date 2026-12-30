"""PPO rows (``build/bin/ppo_rows``, ``lib/headless/ppo_rows_from_records.dart``) as torch tensors.

One row per play decision and per Tichu and Grand Tichu call decision of a learner seat, in game order: the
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

from rl.common.qnet import BELIEF_MARGINALS
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, RECEIVED

if TYPE_CHECKING:
    from pathlib import Path

VERSION = 2
HEAD_INTS = 10  # kind, n, chosen, match, round, seat, number, us, them, v
HEAD_BYTES = 8 + 56  # first, double, last, first now, calls x 4, holders x 56
HEAD_WORDS = HEAD_INTS + HEAD_BYTES // 4
PARSERS = 4  # files read at once (numpy releases the GIL)
CARDS = 56
CALL_FEATURE_COUNT = ACTION_OFFSET + RECEIVED  # Dart callFeatureCount
PLAY, CALL, GRAND = 0, 1, 2  # decision kinds: a play, a Tichu call, a Grand Tichu call


@dataclass
class PpoRows:
    """A chunk's decisions; ``a`` holds every play's actions back to back (``starts``; a call has none)."""

    s: torch.Tensor  # (D, ACTION_OFFSET) float16 state features (plays: with the belief inputs, if the actor has them)
    a: torch.Tensor  # (rows, ACTION_FEATURE_COUNT) float16 action features
    starts: torch.Tensor  # (D + 1,) long
    kind: torch.Tensor  # (D,) long, PLAY, CALL or GRAND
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


def _words(path: Path) -> tuple[np.ndarray, int]:
    """Return the packed rows of ``path`` as int32 words and a play's state width, after checking its header line."""
    with path.open("rb") as f:
        line = f.readline()
    head = json.loads(line)
    want = (ACTION_FEATURE_COUNT, CALL_FEATURE_COUNT, VERSION)
    states = (ACTION_OFFSET, ACTION_OFFSET + BELIEF_MARGINALS)
    if head["s"] not in states or (head["a"], head.get("c"), head.get("version")) != want:
        msg = f"{path}: rows {head}, this trainer reads s in {states}, a, c, version = {want}"
        raise SystemExit(msg)
    return np.fromfile(path, np.int32, offset=len(line)), int(head["s"])


def _parse(path: Path) -> dict[str, np.ndarray] | None:
    """Read one rows file with whole-array operations (a Python loop only finds where each row starts)."""
    words, width = _words(path)
    ints = memoryview(words)
    tails: list[int] = []  # each row's floats after the state features
    plays: list[bool] = []
    at = 0
    while at < len(ints):
        play = ints[at] == PLAY
        tail = ints[at + 1] * ACTION_FEATURE_COUNT if play else RECEIVED + 1
        tails.append(tail)
        plays.append(play)
        at += HEAD_WORDS + (width if play else ACTION_OFFSET) + tail
    if not tails:
        return None
    n = len(tails)
    play_rows = np.asarray(plays)
    states = np.where(play_rows, width, ACTION_OFFSET)
    lengths = np.stack([np.full(n, HEAD_WORDS), states, np.asarray(tails)], 1).ravel()

    def part(chosen: list[bool] | np.ndarray, column: int) -> np.ndarray:
        """Return the words of one column (0 header, 1 state, 2 tail) of the ``chosen`` rows."""
        keep = np.zeros((n, 3), np.bool_)
        keep[:, column] = chosen
        return words[np.repeat(keep.ravel(), lengths)]

    def state() -> np.ndarray:
        """Return every row's state features; a call's have no belief inputs (zeros)."""
        s = np.zeros((n, width), np.float16)
        s[play_rows] = part(play_rows, 1).view(np.float32).reshape(-1, width)
        s[~play_rows, :ACTION_OFFSET] = part(~play_rows, 1).view(np.float32).reshape(-1, ACTION_OFFSET)
        return s

    every = np.ones(n, np.bool_)
    header = part(every, 0).reshape(n, HEAD_WORDS)
    calls = part(~play_rows, 2).view(np.float32).reshape(-1, RECEIVED + 1)
    return {
        "i": header[:, :HEAD_INTS].astype(np.int64),
        "b": header[:, HEAD_INTS:].copy().view(np.int8).astype(np.int64),
        "s": state(),
        "a": part(play_rows, 2).view(np.float32).astype(np.float16).reshape(-1, ACTION_FEATURE_COUNT),
        "r": calls[:, :RECEIVED].astype(np.float16),
        "m": calls[:, RECEIVED].copy(),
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
        call_rows=torch.nonzero(kind != PLAY).squeeze(1),
        received=torch.from_numpy(np.concatenate([p["r"] for p in parts])),
        margin=torch.from_numpy(np.concatenate([p["m"] for p in parts])),
    )
