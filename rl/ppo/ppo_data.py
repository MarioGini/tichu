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

from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, RECEIVED

if TYPE_CHECKING:
    from pathlib import Path

VERSION = 3
HEAD_INTS = 11  # kind, n, chosen, match, round, seat, number, us, them, v, round inputs on
HEAD_BYTES = 8 + 56  # first, double, last, first now, calls x 4, holders x 56
HEAD_WORDS = HEAD_INTS + HEAD_BYTES // 4
PARSERS = 2  # files read at once (numpy releases the GIL); more need too much memory
CARDS = 56
CALL_FEATURE_COUNT = ACTION_OFFSET + RECEIVED  # Dart callFeatureCount
RECENT_MOVES, MOVE_WIDTH = 20, 58  # Dart recentMoveLimit, recentMoveWidth
ROUND_INPUT_COUNT = RECENT_MOVES * MOVE_WIDTH + 2 * RECEIVED  # Dart roundInputCount
PLAY, CALL, GRAND, SCHUPF = 0, 1, 2, 3  # decision kinds: a play, a Tichu call, a Grand Tichu call, a schupf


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
    call_rows: torch.Tensor  # (C,) long, the decisions that are no plays (calls and schupfs)
    received: torch.Tensor  # (C, RECEIVED) float16, the call features after the state features
    margin: torch.Tensor  # (C,) float32, the heuristic's margin (its strength minus the threshold it calls at)
    on: torch.Tensor  # int16, every decision's round inputs that are 1, back to back (Dart roundInputs)
    on_starts: torch.Tensor  # (D + 1,) long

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
        """Return the positions in ``call_rows`` of the decisions of ``kind`` (CALL, GRAND or SCHUPF)."""
        return torch.nonzero(self.kind[self.call_rows] == kind).squeeze(1)


def _words(path: Path) -> np.ndarray:
    """Return the packed rows of ``path`` as int32 words, after checking its header line."""
    with path.open("rb") as f:
        line = f.readline()
    head = json.loads(line)
    want = (ACTION_OFFSET, ACTION_FEATURE_COUNT, CALL_FEATURE_COUNT, ROUND_INPUT_COUNT, VERSION)
    if (head["s"], head["a"], head.get("c"), head.get("h"), head.get("version")) != want:
        msg = f"{path}: rows {head}, this trainer reads s, a, c, h, version = {want}"
        raise SystemExit(msg)
    return np.fromfile(path, np.int32, offset=len(line))


def _parse(path: Path) -> dict[str, np.ndarray] | None:
    """Read one rows file with whole-array operations (a Python loop only finds where each row starts)."""
    words = _words(path)
    ints = memoryview(words)
    tails: list[int] = []  # each row's floats after the state features
    plays: list[bool] = []
    ons: list[int] = []  # each row's round inputs that are 1
    at = 0
    while at < len(ints):
        play = ints[at] == PLAY
        tail = ints[at + 1] * ACTION_FEATURE_COUNT if play else RECEIVED + 1
        tails.append(tail)
        plays.append(play)
        ons.append(ints[at + HEAD_INTS - 1])
        at += HEAD_WORDS + ACTION_OFFSET + tail + ons[-1]
    if not tails:
        return None
    n = len(tails)
    lengths = np.stack(
        [np.full(n, HEAD_WORDS), np.full(n, ACTION_OFFSET), np.asarray(tails), np.asarray(ons)], 1
    ).ravel()

    def part(chosen: list[bool] | np.ndarray, column: int) -> np.ndarray:
        """Return the words of one column (0 header, 1 state, 2 tail, 3 round inputs) of the ``chosen`` rows."""
        keep = np.zeros((n, 4), np.bool_)
        keep[:, column] = chosen
        return words[np.repeat(keep.ravel(), lengths)]

    every = np.ones(n, np.bool_)
    play_rows = np.asarray(plays)
    header = part(every, 0).reshape(n, HEAD_WORDS)
    calls = part(~play_rows, 2).view(np.float32).reshape(-1, RECEIVED + 1)
    return {
        "i": header[:, :HEAD_INTS].astype(np.int64),
        "b": header[:, HEAD_INTS:].copy().view(np.int8).astype(np.int64),
        "s": part(every, 1).view(np.float32).astype(np.float16).reshape(n, ACTION_OFFSET),
        "a": part(play_rows, 2).view(np.float32).astype(np.float16).reshape(-1, ACTION_FEATURE_COUNT),
        "r": calls[:, :RECEIVED].astype(np.float16),
        "m": calls[:, RECEIVED].copy(),
        "on": part(every, 3).astype(np.int16),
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

    def joined(key: str) -> torch.Tensor:
        """Return one array of every file, and free the parts."""
        return torch.from_numpy(np.concatenate([p.pop(key) for p in parts]))

    i = joined("i")
    b = joined("b")
    kind = i[:, 0].clone()
    starts = torch.zeros(len(i) + 1, dtype=torch.long)
    torch.cumsum(torch.where(kind == PLAY, i[:, 1], 0), 0, out=starts[1:])
    on_starts = torch.zeros(len(i) + 1, dtype=torch.long)
    torch.cumsum(i[:, HEAD_INTS - 1], 0, out=on_starts[1:])
    return PpoRows(
        s=joined("s"),
        a=joined("a"),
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
        received=joined("r"),
        margin=joined("m"),
        on=joined("on"),
        on_starts=on_starts,
    )
