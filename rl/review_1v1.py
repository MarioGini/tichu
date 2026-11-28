#!/usr/bin/env python3
"""Check how often the bot's one-on-one endgame play is perfect, and where it is not.

Reads ``build/bin/review_1v1`` rows (exact minimax value of every legal action). Loss = best - chosen.

  rl/.venv/bin/python rl/review_1v1.py rl/outputs/review_1v1/net.jsonl
"""

from __future__ import annotations

import collections
import json
import pathlib
import sys
from typing import TYPE_CHECKING, Any

import numpy as np

if TYPE_CHECKING:
    from collections.abc import Callable

BIG_LOSS = 50  # points
LARGEST = 12
RANKS = {"Dog": 0, "1": 1, "T": 10, "J": 11, "Q": 12, "K": 13, "A": 14, "Ph": 15, "Dr": 16}


def kind(row: dict[str, Any], i: int) -> str:
    """Return the kind (pass, dragon gift, play) of action ``i``."""
    a = row["actions"][i]
    if a == "pass":
        return "pass"
    return "dragon" if a.startswith("dragon") else "play"


def shape(a: str) -> str:
    """Return the shape of a play by its card count."""
    n = len(a.split())
    return {1: "single", 2: "pair", 3: "triple"}.get(n, f"{n} cards")


def rank(tok: str) -> int:
    """Return the rank of a card token."""
    return RANKS[tok] if tok in RANKS else int(tok)


def _situation(r: dict[str, Any]) -> str:
    if r["kind"] == "dragon":
        return "Dragon gift"
    if r["leading"]:
        return "lead"
    return "follow, I win the trick" if r["winner_is_me"] else "follow"


def _sizes(r: dict[str, Any]) -> str:
    me, opp = len(r["me"].split()), len(r["opp"].split())
    return "I have fewer" if me < opp else ("equal" if me == opp else "I have more")


def _first_out(r: dict[str, Any]) -> str:
    return {True: "my team went out first", False: "opponents went out first", None: "?"}[r["first_out_mine"]]


def _split(
    rows: list[dict[str, Any]], loss: np.ndarray, choice: np.ndarray, name: str, key: Callable[[dict[str, Any]], object]
) -> None:
    """Print perfection and loss per group of the decisions where the move matters."""
    groups: dict[object, list[float]] = collections.defaultdict(list)
    for r, lo, c in zip(rows, loss, choice, strict=True):
        if c:
            groups[key(r)].append(lo)
    print(f"\n  by {name} (decisions where the move matters):")
    for k, values in sorted(groups.items(), key=lambda kv: -len(kv[1])):
        ls = np.array(values)
        per_error = ls[ls > 0].mean() if (ls > 0).any() else 0
        print(
            f"    {k!s:34s} n={len(ls):6d}  perfect {100 * (ls == 0).mean():5.1f} %  "
            f"mean loss {ls.mean():6.2f}  per error {per_error:6.1f}"
        )


def error_type(r: dict[str, Any]) -> str:
    """Classify a wrong move."""
    bests = [i for i, v in enumerate(r["values"]) if v == max(r["values"])]
    bk = {kind(r, i) for i in bests}
    if r["kind"] == "dragon":
        return "Dragon to the wrong opponent"
    if kind(r, r["chosen"]) == "pass":
        return "passed, should have played"
    if "pass" in bk and "play" not in bk:
        return "played, should have passed"
    ca, ba = r["actions"][r["chosen"]], r["actions"][int(np.argmax(r["values"]))]
    if r["leading"]:
        return f"led {shape(ca)}, should lead {shape(ba)}" if shape(ca) != shape(ba) else f"led the wrong {shape(ca)}"
    cr, br = max(rank(x) for x in ca.split()), max(rank(x) for x in ba.split())
    if cr > br:
        return "beat too high (kept a lower card)"
    return "beat too low" if cr < br else "wrong cards (same rank)"


def _errors(rows: list[dict[str, Any]], loss: np.ndarray) -> None:
    types: collections.Counter[str] = collections.Counter()
    type_loss: dict[str, float] = collections.defaultdict(float)
    examples = []
    for r, lo in zip(rows, loss, strict=True):
        if lo <= 0:
            continue
        t = error_type(r)
        types[t] += 1
        type_loss[t] += lo
        examples.append((lo, t, r))
    tot = sum(types.values())
    print(f"\n  error types ({tot} errors):")
    for t, k in types.most_common():
        print(
            f"    {t:40s} {k:6d} ({100 * k / tot:4.1f} %)  total loss share {100 * type_loss[t] / loss.sum():4.1f} %  "
            f"mean {type_loss[t] / k:5.1f}"
        )
    print("\n  largest errors:")
    for lo, t, r in sorted(examples, key=lambda e: -e[0])[:LARGEST]:
        acts = ", ".join(f"{a}={v:+d}" for a, v in zip(r["actions"], r["values"], strict=True))
        print(
            f"    -{lo:.0f} [{t}] me: {r['me']} | opp: {r['opp']} | "
            f"trick: {r['trick'] or '-'} ({r['trick_points']} pts)"
            f" | chose {r['actions'][r['chosen']]} | {acts}"
        )


def report(path: str) -> None:
    """Print the review of one rows file."""
    with pathlib.Path(path).open(encoding="utf-8") as fh:
        rows = [json.loads(line) for line in fh]
    loss = np.array([max(r["values"]) - r["values"][r["chosen"]] for r in rows], dtype=float)
    choice = np.array([len(set(r["values"])) > 1 for r in rows])  # the move matters
    err = loss > 0
    print(f"\n######## {path}: {len(rows)} one-on-one decisions (<= 10 cards in the two hands)")
    print(f"  the move matters (actions differ in value): {100 * choice.mean():.1f} %")
    print(
        f"  perfect: {100 * (1 - err.mean()):.1f} % of all, "
        f"{100 * (1 - err[choice].mean()):.1f} % of those where it matters"
    )
    print(
        f"  mean loss {loss.mean():.2f} points per decision; per error {loss[err].mean():.1f}; "
        f"errors >= 50 points: {(loss >= BIG_LOSS).sum()} ({100 * (loss >= BIG_LOSS).mean():.1f} %)"
    )
    _split(rows, loss, choice, "situation", _situation)
    _split(rows, loss, choice, "cards in the two hands", lambda r: len(r["me"].split()) + len(r["opp"].split()))
    _split(rows, loss, choice, "my cards vs opponent's", _sizes)
    _split(rows, loss, choice, "first player out", _first_out)
    _errors(rows, loss)


if __name__ == "__main__":
    for p in sys.argv[1:]:
        report(p)
