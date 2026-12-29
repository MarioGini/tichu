#!/usr/bin/env python3
"""Sum up ``build/bin/search_check``: how much better a search's moves are than the play net's.

  rl/.venv/bin/python -m rl.eval.search_check rows1.jsonl rows2.jsonl

Per search: how often it leaves the net's move, what that is worth when it does (points, played out with the real
hands by the net on every seat) and per decision. ``greedy``: one greedy playout; ``sampled``: the mean of several.
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

HAND_SIZES = ((11, 14), (7, 10), (1, 6))


def mean_se(xs: list[float]) -> tuple[float, float]:
    """Return the mean of ``xs`` and its standard error."""
    n = len(xs)
    m = sum(xs) / n
    return m, math.sqrt(sum((x - m) ** 2 for x in xs) / max(1, n - 1) / n)


def summary(rows: list[dict[str, list[list[float] | None]]], search: int) -> str:
    """Return the line of one search over ``rows``."""
    moved = [pair for row in rows if (pair := row["searches"][search]) is not None]
    if not moved:
        return "never leaves the net's move"
    share = len(moved) / len(rows)
    greedy, greedy_se = mean_se([pair[0] for pair in moved])
    sampled, sampled_se = mean_se([pair[1] for pair in moved])
    return (
        f"leaves {100 * share:4.1f} %  worth: greedy {greedy:+5.1f} ± {greedy_se:.1f}, "
        f"sampled {sampled:+5.1f} ± {sampled_se:.1f}; per decision {share * sampled:+.2f} ± {share * sampled_se:.2f}"
    )


def main() -> None:
    """Print the summary of the files on the command line."""
    rows = [json.loads(line) for path in sys.argv[1:] for line in Path(path).read_text("utf-8").splitlines()]
    print(f"{len(rows)} decisions")
    for search in range(len(rows[0]["searches"])):
        print(f"search {search + 1}: {summary(rows, search)}")
        for low, high in HAND_SIZES:
            part = [row for row in rows if low <= row["cards"] <= high]
            if part:
                print(f"   {low:2}-{high:2} cards: {summary(part, search)}")


if __name__ == "__main__":
    main()
