#!/usr/bin/env python3
"""Audit the bot's Tichu / Grand Tichu calls on exact counterfactual labels (``--counterfactual-calls``).

cf = R(call) - R(no call) on the same deal, at three points: grand (8 cards), pre (14 cards, before the
schupf) and tichu (the first card played). Reports the rule's value, the best strength threshold and
the value by strength bucket.

  rl/.venv/bin/python rl/call_audit.py rl/outputs/calls_v8/cf_*.jsonl
"""

from __future__ import annotations

import collections
import itertools
import json
import pathlib
import sys
from typing import Any

import numpy as np

NORMAL = 52
MJ, DOG, PH, DR = 52, 53, 54, 55
ACE, KING, QUEEN = 12, 11, 10  # rank index s % 13
QUAD = 4
MIN_BUCKET = 20


def grand_strength(hand: list[int]) -> float:
    """Return DefaultTichuCallStrategy.grandStrength of card slots."""
    cnt = collections.Counter(s % 13 for s in hand if s < NORMAL)

    def n(slot: int) -> int:
        return sum(1 for s in hand if s == slot)

    quads = sum(1 for v in cnt.values() if v == QUAD)
    return 3 * n(DR) + 3 * n(PH) + cnt[ACE] + (cnt[KING] + cnt[QUEEN]) / 3 + 4 * quads - n(DOG)


def _read(paths: list[str]) -> dict[str, list[dict[str, Any]]]:
    rows: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    for p in paths:
        with pathlib.Path(p).open(encoding="utf-8") as fh:
            for line in fh:
                if '"cf"' not in line:
                    continue
                r = json.loads(line)
                r["_f"] = p
                if r.get("explore"):
                    continue
                k = r["call"]
                r["score"] = grand_strength(r["hand"]) if k == "grand" else r["strength"]
                rows[k].append(r)
    return rows


def _report(title: str, sub: list[dict[str, Any]]) -> None:
    """Print one decision point's audit."""
    cf = np.array([r["cf"] for r in sub], dtype=float)
    sc = np.array([r["score"] for r in sub], dtype=float)
    called = np.array([r["called"] for r in sub], dtype=bool)
    n = len(sub)
    print(f"\n=== {title}: {n} decisions, the rule calls {100 * called.mean():.1f} % ===")
    cur = (cf * called).sum() / n
    se = (cf * called).std(ddof=1) / n**0.5
    print(f"  value of the rule's calls: {cur:+.2f} ± {se:.2f} pts per decision (vs never calling)")
    print(
        f"  hindsight (call iff cf > 0): {np.maximum(cf, 0).mean():+.2f}; "
        f"calls with cf > 0: {100 * (cf > 0).mean():.1f} %"
    )
    if called.any():
        print(f"  rule's calls: mean cf {cf[called].mean():+.1f}, positive {100 * (cf[called] > 0).mean():.1f} %")
    if (~called).any():
        print(f"  rule's non-calls: mean cf {cf[~called].mean():+.1f} (calling them instead)")
    ths = np.unique(np.quantile(sc, np.linspace(0.5, 0.999, 60)))
    best = max(ths, key=lambda t: (cf * (sc >= t)).mean())
    bv = (cf * (sc >= best)).mean()
    print(
        f"  best threshold on the strength score: {best:.2f} -> {bv:+.2f} pts per decision, "
        f"calls {100 * (sc >= best).mean():.1f} %"
    )
    qs = np.quantile(sc, [0, 0.5, 0.75, 0.9, 0.95, 0.98, 0.99, 1.0])
    print("  mean cf by strength bucket (score range: n, mean cf, P(cf > 0)):")
    for lo, hi in itertools.pairwise(qs):
        m = (sc >= lo) & (sc <= hi) if hi == qs[-1] else (sc >= lo) & (sc < hi)
        if m.sum() < MIN_BUCKET:
            continue
        print(f"    [{lo:5.2f}, {hi:5.2f}): {m.sum():6d}  {cf[m].mean():+7.1f}  {100 * (cf[m] > 0).mean():5.1f} %")


def _timing(rows: dict[str, list[dict[str, Any]]]) -> None:
    """Print the value of calling before the schupf for hands the rule calls at the first card."""
    pre = {(r["_f"], r["episode"], r["round"], r["seat"]): r for r in rows["pre"]}
    tich = {(r["_f"], r["episode"], r["round"], r["seat"]): r for r in rows["tichu"]}
    callers = [(pre[k], tich[k]) for k in pre.keys() & tich.keys() if tich[k]["called"]]
    if not callers:
        return
    cfp = np.array([p["cf"] for p, _ in callers])
    print(f"\n=== timing: {len(callers)} hands the rule calls at the first card ===")
    print(
        f"  calling already before the schupf instead of waiting: mean {cfp.mean():+.1f} "
        f"± {cfp.std(ddof=1) / len(cfp) ** 0.5:.1f} pts, better in {100 * (cfp > 0).mean():.1f} %"
    )


def main(paths: list[str]) -> None:
    """Print the call audit of the bc-jsonl files ``paths``."""
    rows = _read(paths)
    for kind in ("grand", "pre", "tichu"):
        for opp in (False, True) if kind == "tichu" else (None,):
            sub = [r for r in rows[kind] if opp is None or r["opp_called"] == opp]
            if sub:
                suffix = "" if opp is None else (" (an opponent already called)" if opp else " (no opponent call)")
                _report(kind + suffix, sub)
    _timing(rows)


if __name__ == "__main__":
    main(sys.argv[1:])
