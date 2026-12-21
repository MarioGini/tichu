#!/usr/bin/env python3
"""Duplicate duel between two bots: every deal sequence twice with the seats swapped (same ``--deal-seed``).

Side B defaults to the shipped bot (``BASELINE``). Whole AIs (``headless --ai``, ``lib/headless/ai_specs.dart``)
bring their own nets and search; against one, side B defaults to the shipped AI with its search (``--opponent-ai=v10``).

  rl/.venv/bin/python -m rl.eval.duel --a="--nn-policy=new.safetensors" --deals=1000
  rl/.venv/bin/python -m rl.eval.duel --a="--heuristic=latest,lowLeadPreference:4" --b="--opponent-heuristic=latest"
  rl/.venv/bin/python -m rl.eval.duel --a="--ai=value-search:value=value.safetensors,leaf=8" --deals=500
"""

from __future__ import annotations

import argparse
import json
import math
import shlex
import sys
import tempfile
from pathlib import Path

from rl.common.headless_runner import run_headless_sharded

SIDES = 2  # every deal is played from both seatings
# The default opponent: the former shipped bot, v10 with the learned schupf.
BASELINE = (
    "--opponent-policy=assets/bots/tichu_q_v10.safetensors "
    "--opponent-schupf-net=assets/bots/tichu_schupf_v5.safetensors --opponent-schupf-extended"
)
AI_BASELINE = "--opponent-ai=v10"


def _read_side(
    out: Path,
    *,
    a_team: int,
    per_deal: dict[int, list[tuple[float, float]]],
    abandoned: set[int],
) -> None:
    """Add one seating's games to ``per_deal`` as A's (score, margin); note abandoned games."""
    with out.open("r", encoding="utf-8") as fh:
        for line in fh:
            if not line.strip():
                continue
            row = json.loads(line)
            if row.get("abandoned"):
                abandoned.add(int(row["episode"]))
                print(f"abandoned episode {row['episode']} (A on team {a_team}): {row['abandoned']}", file=sys.stderr)
                continue
            t1 = int(row.get("team_one_total", 0))
            t2 = int(row.get("team_two_total", 0))
            w = row.get("winner")
            score = 0.5 if w is None else float(int(w) == a_team)  # a draw is half a win
            margin = float(t1 - t2 if a_team == 0 else t2 - t1)
            per_deal.setdefault(int(row["episode"]), []).append((score, margin))


def duel(
    a: list[str],
    b: list[str],
    *,
    deals: int,
    seed: int = 4242,
    shards: int = 0,
) -> dict[str, float]:
    """Play ``deals`` deal sequences twice (headless default target score); return A's paired results."""
    per_deal: dict[int, list[tuple[float, float]]] = {}
    # Games an external bot could not finish (headless writes "abandoned"):
    # both seatings of such a deal are dropped.
    abandoned: set[int] = set()
    with tempfile.TemporaryDirectory(prefix="tichu_duel_") as td:
        for swap in (False, True):
            out = Path(td) / f"side_{int(swap)}.jsonl"
            run_headless_sharded(
                base_args=[
                    f"--deal-seed={seed}",
                    "--mixed",
                    "--format=summary",
                    *a,
                    *b,
                    *(["--swap-teams"] if swap else []),
                ],
                seed=seed + int(swap),
                episodes=deals,
                output_path=out,
                shards=shards or None,
            )
            _read_side(out, a_team=1 if swap else 0, per_deal=per_deal, abandoned=abandoned)
    pairs = [v for k, v in per_deal.items() if len(v) == SIDES and k not in abandoned]
    wins = [(x[0] + y[0]) / 2 for x, y in pairs]
    margins = [(x[1] + y[1]) / 2 for x, y in pairs]

    def mean_se(xs: list[float]) -> tuple[float, float]:
        m = sum(xs) / len(xs)
        var = sum((x - m) ** 2 for x in xs) / max(1, len(xs) - 1)
        return m, math.sqrt(var / len(xs))

    win, win_se = mean_se(wins)
    margin, margin_se = mean_se(margins)
    return {
        "deals": len(pairs),
        "abandoned": len(abandoned),
        "win_rate": 100 * win,
        "win_rate_se": 100 * win_se,
        "margin": margin,
        "margin_se": margin_se,
    }


def main() -> None:
    """Run a duel from the command line."""
    p = argparse.ArgumentParser(description="Duplicate duel between two bots")
    p.add_argument("--a", default="", help="headless args of side A (e.g. --nn-policy=.. --schupf-net=..)")
    p.add_argument(
        "--b",
        default=None,
        help="headless args of side B (default: the shipped bot, v10 + learned schupf, with its search against "
        "an --ai side; '' for the play net of side A with the hand-written schupf)",
    )
    p.add_argument("--deals", type=int, default=1000)
    p.add_argument("--seed", type=int, default=4242)
    p.add_argument("--target-score", type=int, default=1000)
    p.add_argument("--shards", type=int, default=0)
    p.add_argument("--label", default="")
    args = p.parse_args()
    if args.b is None:
        args.b = AI_BASELINE if "--ai=" in args.a else BASELINE
    r = duel(
        [*shlex.split(args.a), f"--target-score={args.target_score}"],
        shlex.split(args.b),
        deals=args.deals,
        seed=args.seed,
        shards=args.shards,
    )
    label = args.label or f"A[{args.a}] vs B[{args.b}]"
    print(
        f"{label}: A wins {r['win_rate']:.1f}% ± {r['win_rate_se']:.1f}  "
        f"margin {r['margin']:+.0f} ± {r['margin_se']:.0f}  ({r['deals']} deals x 2"
        + (f", {r['abandoned']} abandoned" if r["abandoned"] else "")
        + ")",
        flush=True,
    )


if __name__ == "__main__":
    main()
