"""Bring rollout data of any older feature layout to the current one.

New features derivable from old ones go in ``UPGRADES``; the rest in ``UNRECOVERABLE`` (stay 0, reported).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING, Any

import numpy as np

if TYPE_CHECKING:
    from collections.abc import Callable

from rl.schema import ACTION_FEATURE_COUNT, SPEC, STATE_FEATURE_COUNT, pad_action, pad_state

CURRENT = SPEC.version

UNSEEN = SPEC.group("unseen").offset
SEATS = SPEC.group("seats").offset
BEAT = 54  # offset of the beatability features in the action group


# Action type one-hots (columns 0..8): pass single pair triplet fh straight pairstr bomb dog.
SINGLE, PAIR, TRIPLE, FULL_HOUSE, STRAIGHT, PAIR_STRAIGHT = 1, 2, 3, 4, 5, 6
ACE = 14
ON = 0.5  # 0/1 features are on above this


@dataclass(frozen=True)
class _Unseen:
    """Unseen cards: count per rank (index 1 = Mah Jong, 2..14), and the specials."""

    u: np.ndarray
    dog: np.ndarray
    phx: np.ndarray
    dragon: np.ndarray


def _unseen(st: np.ndarray) -> _Unseen:
    u = np.zeros((st.shape[0], ACE + 1), np.int32)
    u[:, 2 : ACE + 1] = np.rint(st[:, UNSEEN : UNSEEN + 13] * 4).astype(np.int32)
    u[:, 1] = np.rint(st[:, UNSEEN + 13]).astype(np.int32)
    return _Unseen(u, st[:, UNSEEN + 14] > ON, st[:, UNSEEN + 15] > ON, st[:, UNSEEN + 16] > ON)


def _set_beaters(un: _Unseen, kind: np.ndarray, higher: np.ndarray, uses_dragon: np.ndarray) -> np.ndarray:
    """Count the higher singles, pairs, triples and full houses the unseen cards make."""
    u, phx = un.u, un.phx
    count = np.zeros(u.shape[0], np.int32)
    count = np.where((kind == SINGLE) & ~uses_dragon, (u * higher).sum(1) + phx + un.dragon, count)
    for k, t in ((2, PAIR), (3, TRIPLE)):
        ok = (u >= k) | (phx[:, None] & (u == k - 1))
        count = np.where(kind == t, (ok & higher).sum(1), count)
    ok = (u >= TRIPLE) | (phx[:, None] & (u == PAIR))
    return np.where(kind == FULL_HOUSE, (ok & higher).sum(1), count)


def _run_beaters(
    need: np.ndarray,
    phx_fills: Callable[[np.ndarray], np.ndarray],
    v: np.ndarray,
    length: np.ndarray,
    lowest: int,
) -> np.ndarray:
    """Count the runs of ``length`` ranks (from ``lowest`` up) above ``v`` that ``need`` per rank allows."""
    rows = need.shape[0]
    pre = np.concatenate([np.zeros((rows, 1), np.int32), np.cumsum(need, 1)], 1)  # pre[:, r+1] = sum need[0..r]
    vfloor = np.floor(v + 0.25).astype(np.int32)
    cnt = np.zeros(rows, np.int32)
    for top in range(2, ACE + 1):
        low = top - length + 1
        valid = (top >= vfloor + 1) & (low >= lowest)
        lowc = np.clip(low, lowest, ACE)
        missing = pre[:, top + 1] - pre[np.arange(rows), lowc]
        good = (missing == 0) | ((missing == 1) & phx_fills(lowc))
        cnt += (valid & good).astype(np.int32)
    return cnt


def beat_features(s: np.ndarray, a: np.ndarray, group: np.ndarray) -> np.ndarray:
    """Return the (rows, 4) v9 beatability features of action rows ``a`` in states ``s[group]``."""
    st = s[group].astype(np.float32)
    act = a.astype(np.float32)
    un = _unseen(st)
    v = act[:, 9] * 25.0
    n = np.rint(act[:, 10] * 14).astype(np.int32)
    kind = np.where(act[:, 0:9].max(axis=1) > ON, np.argmax(act[:, 0:9], axis=1), -1)
    # Values are whole or .5 (Phoenix): a quarter-point margin absorbs the float16 rounding of value / 25.
    higher = np.arange(ACE + 1)[None, :] > v[:, None] + 0.25
    higher[:, :2] = False  # beaters of pairs etc. are ranks 2..14
    count = _set_beaters(un, kind, higher, act[:, 13] > ON)
    straight = kind == STRAIGHT
    if straight.any():
        # A Phoenix fills one gap, but not a missing Mah Jong.
        def phx_fills(lowc: np.ndarray) -> np.ndarray:
            return un.phx & ~((lowc == 1) & (un.u[:, 1] < 1))

        count = np.where(straight, _run_beaters((un.u < 1).astype(np.int32), phx_fills, v, n, 1), count)
    pair_straight = kind == PAIR_STRAIGHT
    if pair_straight.any():
        need = np.clip(2 - un.u, 0, None)
        count = np.where(pair_straight, _run_beaters(need, lambda _: un.phx, v, n // 2, 2), count)
    return _normalise(count, kind, un, st, n)


def _normalise(count: np.ndarray, kind: np.ndarray, un: _Unseen, st: np.ndarray, n: np.ndarray) -> np.ndarray:
    out = np.zeros((count.shape[0], 4), np.float32)
    pos = count > 0
    out[:, 0] = np.where(pos, np.clip(count / np.where(kind == SINGLE, 16.0, 13.0), 0, 1), 0)
    total = un.u[:, 1 : ACE + 1].sum(1) + un.phx + un.dragon + un.dog
    out[:, 1] = np.where(pos & (kind == SINGLE) & (total > 0), np.clip(count / np.maximum(total, 1), 0, 1), 0)
    left = np.rint(st[:, SEATS] * 14).astype(np.int32)
    right = np.rint(st[:, SEATS + 18] * 14).astype(np.int32)
    out[:, 2] = (pos & (left >= n)).astype(np.float32)
    out[:, 3] = (pos & (right >= n)).astype(np.float32)
    return out


def groups(starts: np.ndarray) -> np.ndarray:
    """Return each row's decision index."""
    lens = np.diff(starts)
    return np.repeat(np.arange(lens.size), lens)


def infer_version(s_width: int, a_width: int) -> int:
    """Guess the schema version of an untagged cache from its widths."""
    if s_width >= STATE_FEATURE_COUNT:
        return CURRENT
    if a_width >= ACTION_FEATURE_COUNT and s_width >= SPEC.group("partner_signal").offset:
        return 9
    if s_width >= SPEC.group("passed").offset + 51:
        return 8
    if s_width >= SPEC.group("passed").offset:
        return 7
    return 6


def _beat(d: dict[str, Any]) -> None:
    g = groups(d["starts"])
    for i in range(0, d["a"].shape[0], 2_000_000):
        sl = slice(i, i + 2_000_000)
        d["a"][sl, BEAT : BEAT + 4] = beat_features(d["s"], d["a"][sl], g[sl]).astype(d["a"].dtype)


# (version that introduced the features, function filling them in place)
UPGRADES = [(9, _beat)]

# (version, group): features older data cannot provide.
UNRECOVERABLE = [
    (8, "passed: which card I passed to whom (not in the old features)"),
    (10, "partner_signal: high cards the partner promised (make the rows again from the game records)"),
]


def upgrade(d: dict[str, Any]) -> tuple[dict[str, Any], list[str]]:
    """Pad ``d`` to the current layout and fill derivable features; return (d, unrecoverable groups)."""
    version = int(d["schema_version"]) if "schema_version" in d else infer_version(d["s"].shape[1], d["a"].shape[1])
    d["s"] = pad_state(d["s"])
    d["a"] = pad_action(d["a"])
    for v, fn in UPGRADES:
        if version < v:
            if not d["a"].flags.writeable:
                d["a"] = d["a"].copy()
            fn(d)
    notes = [what for v, what in UNRECOVERABLE if version < v]
    d["schema_version"] = np.int16(CURRENT)
    return d, notes
