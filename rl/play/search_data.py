"""Rows of ``build/bin/search_labels`` (``lib/headless/search_labels.dart``) as torch tensors.

One decision per row: the play net's inputs (state features, every option's features), the round's moves for a net
that reads them, and what every played-out option is worth against the net's move, over two halves of the deals.
"""

from __future__ import annotations

import itertools
import json
from dataclasses import dataclass
from typing import TYPE_CHECKING

import numpy as np
import torch

from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET

if TYPE_CHECKING:
    from pathlib import Path

VERSION = 1
HEAD_INTS = 7  # options, the net's move, match, round, action number, seat, moves
CARDS = 56
MOVE_FIELDS = 7  # Dart moveFieldCount
MOVES = 128  # Dart moveLimit


@dataclass
class SearchRows:
    """Decisions; ``a`` and ``worth`` hold every decision's options back to back (``starts``)."""

    s: torch.Tensor  # (D, ACTION_OFFSET) float16 state features
    a: torch.Tensor  # (rows, ACTION_FEATURE_COUNT) float16 option features
    starts: torch.Tensor  # (D + 1,) long
    chosen: torch.Tensor  # (D,) long, the net's move
    match: torch.Tensor  # (D,) long, unique over the files
    t: torch.Tensor  # (D, 56) int8, the move that played each card (Dart MoveSequence.playedAt)
    q: torch.Tensor  # (D, MOVES, MOVE_FIELDS) int8, the round's moves, -1 after the last
    worth: torch.Tensor  # (rows, 2) float32, points over the net's move in each half of the deals; NaN: not played


def _words(path: Path) -> np.ndarray:
    """Return the packed rows of ``path`` as int32 words, after checking its header line."""
    with path.open("rb") as f:
        line = f.readline()
    head = json.loads(line)
    want = {"s": ACTION_OFFSET, "a": ACTION_FEATURE_COUNT, "q": MOVE_FIELDS, "version": VERSION}
    if head != want:
        msg = f"{path}: rows {head}, this trainer reads {want}"
        raise SystemExit(msg)
    return np.fromfile(path, np.int32, offset=len(line))


def _row(words: np.ndarray, at: int) -> tuple[dict[str, np.ndarray], int]:
    """Return the row that starts at word ``at`` and where the next one starts."""
    head = words[at : at + HEAD_INTS]
    options, moves = int(head[0]), int(head[6])
    bounds = [HEAD_INTS, CARDS // 4, (moves * MOVE_FIELDS + 3) // 4, ACTION_OFFSET, options * ACTION_FEATURE_COUNT]
    ends = at + np.cumsum([*bounds, 2 * options])
    played, sequence, state, actions, worth = (words[a:b] for a, b in itertools.pairwise(ends.tolist()))
    q = np.full(MOVES * MOVE_FIELDS, -1, np.int8)
    q[: moves * MOVE_FIELDS] = sequence.view(np.int8)[: moves * MOVE_FIELDS]
    row = {
        "i": head[None].astype(np.int64),
        "s": state.view(np.float32).astype(np.float16)[None],
        "a": actions.view(np.float32).astype(np.float16).reshape(options, -1),
        "t": played.view(np.int8)[None],
        "q": q.reshape(1, MOVES, MOVE_FIELDS),
        "worth": worth.view(np.float32).reshape(2, options).T,
    }
    return row, int(ends[-1])


def _parse(path: Path) -> dict[str, np.ndarray]:
    """Read one rows file."""
    words = _words(path)
    rows = []
    at = 0
    while at < len(words):
        row, at = _row(words, at)
        rows.append(row)
    return {name: np.concatenate([row[name] for row in rows]) for name in rows[0]}


def load(paths: list[Path]) -> SearchRows:
    """Read and join rows files (each file's matches are its own)."""
    parts = [_parse(path) for path in paths]
    matches = 0
    for part in parts:
        ids = np.unique(part["i"][:, 2], return_inverse=True)[1]
        part["i"][:, 2] = ids + matches
        matches += int(ids.max()) + 1

    def join(name: str) -> torch.Tensor:
        return torch.from_numpy(np.concatenate([part[name] for part in parts]))

    i = join("i")
    starts = torch.zeros(len(i) + 1, dtype=torch.long)
    torch.cumsum(i[:, 0], 0, out=starts[1:])
    return SearchRows(
        s=join("s"),
        a=join("a"),
        starts=starts,
        chosen=i[:, 1].clone(),
        match=i[:, 2].clone(),
        t=join("t"),
        q=join("q"),
        worth=join("worth"),
    )
