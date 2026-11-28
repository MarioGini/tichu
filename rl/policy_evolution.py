#!/usr/bin/env python3
"""Compare how play nets choose on the same positions (``--describe --rollout-rate=p`` rows).

Prints the agreement matrix and, per situation, each net's gain (chosen value minus the action average),
paired differences and pass rates. Paired on identical positions, so far less noisy than duels.

  rl/.venv/bin/python rl/policy_evolution.py --jsonl=positions.jsonl --nets=v3=q_v3.safetensors,v8=q_v8.safetensors
"""

from __future__ import annotations

import argparse
import collections
import json
from pathlib import Path
from typing import Any

import numpy as np
import torch

from qnet import QNetwork, load_qnetwork_from_safetensors
from schema import pad_action, pad_state

EARLY, MID = 10, 5  # hand sizes
MIN_ACTIONS = 2

Table = collections.defaultdict[str, collections.defaultdict[str, list[Any]]]


def situation(desc: dict[str, Any], acts: list[str]) -> list[str]:
    """Return the situation tags of a decision."""
    n = len(desc["hand"].split())
    lead = "pass" not in acts and desc["trick_type"] in {"empty", "none"}
    size = "cards>=10" if n >= EARLY else ("cards5-9" if n >= MID else "cards<=4")
    tags = ["all", "lead" if lead else "follow", size]
    if not lead:
        tags.append("follow_partner_trick" if desc["winner"] == "P" else "follow_opp_trick")
    if desc.get("calls"):
        tags.append("some_tichu_called")
    return tags


def _load_nets(spec: str) -> dict[str, QNetwork]:
    nets = {}
    for item in spec.split(","):
        name, path = item.split("=", 1)
        nets[name] = load_qnetwork_from_safetensors(Path(path), torch.device("cpu")).eval()
    return nets


def _read(path: Path) -> list[dict[str, Any]]:
    rows = []
    with path.open(encoding="utf-8") as fh:
        for line in fh:
            if '"q_rollout"' not in line:
                continue
            r = json.loads(line)
            q = r["q_rollout"]
            if all(v is not None for v in q) and len(q) >= MIN_ACTIONS:
                rows.append(r)
    return rows


@torch.no_grad()
def _picks(nets: dict[str, QNetwork], rows: list[dict[str, Any]]) -> dict[str, list[int]]:
    picks: dict[str, list[int]] = {n: [] for n in nets}
    for r in rows:
        s = torch.from_numpy(pad_state(np.asarray([r["state_features"]], dtype=np.float32)).astype(np.float32))
        a = torch.from_numpy(
            pad_action(np.asarray(r["legal_play_action_features"], dtype=np.float32)).astype(np.float32)
        )
        x = torch.cat([s.expand(a.shape[0], -1), a], dim=1)
        for n, net in nets.items():
            picks[n].append(int(net(x).squeeze(-1).argmax()))
    return picks


def _print_agreement(names: list[str], picks: dict[str, list[int]], total: int) -> None:
    print("agreement (% same move)")
    print("      " + "".join(f"{n:>7s}" for n in names))
    for a in names:
        same = [sum(x == y for x, y in zip(picks[a], picks[b], strict=True)) for b in names]
        print(f"{a:6s}" + "".join(f"{100 * k / total:7.1f}" for k in same))


def _tables(names: list[str], picks: dict[str, list[int]], rows: list[dict[str, Any]]) -> tuple[Table, Table]:
    """Return per situation and net: the chosen move's gain over the action average, and pass choices."""
    gain: Table = collections.defaultdict(lambda: collections.defaultdict(list))
    passes: Table = collections.defaultdict(lambda: collections.defaultdict(list))
    for i, r in enumerate(rows):
        q = np.asarray(r["q_rollout"], dtype=np.float64)
        acts = r["desc"]["acts"]
        for n in names:
            v = q[picks[n][i]]
            for t in situation(r["desc"], acts):
                gain[t][n].append(v - q.mean())
                if "pass" in acts:
                    passes[t][n].append(acts[picks[n][i]] == "pass")
    return gain, passes


def _print_tables(names: list[str], gain: Table, passes: Table) -> None:
    by_size = sorted(gain, key=lambda k: -len(gain[k][names[0]]))
    print("\nmean value of the chosen move minus the action average (round points; higher = better)")
    print(f"{'situation':22s}{'n':>7s}" + "".join(f"{n:>8s}" for n in names))
    for t in by_size:
        print(f"{t:22s}{len(gain[t][names[0]]):7d}" + "".join(f"{np.mean(gain[t][n]):8.2f}" for n in names))
    ref = names[-1]
    print(f"\npaired difference to {ref} (chosen-move value, +- standard error)")
    for t in by_size:
        cells = []
        for n in names:
            d = np.asarray(gain[t][n]) - np.asarray(gain[t][ref])
            cells.append(f"{d.mean():+6.2f}±{d.std(ddof=1) / max(1, len(d)) ** 0.5:4.2f}")
        print(f"{t:22s}" + " ".join(cells))
    print("\npass rate when passing is legal (%)")
    for t in sorted(passes, key=lambda k: -len(passes[k][names[0]])):
        print(f"{t:22s}" + "".join(f"{100 * np.mean(passes[t][n]):8.1f}" for n in names))


def main() -> None:
    """Print the comparison."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--jsonl", required=True)
    p.add_argument("--nets", required=True, help="name=path,name=path,...")
    args = p.parse_args()
    nets = _load_nets(args.nets)
    names = list(nets)
    rows = _read(Path(args.jsonl))
    print(f"{len(rows)} labelled decisions with >= 2 actions\n")
    picks = _picks(nets, rows)
    _print_agreement(names, picks, len(rows))
    _print_tables(names, *_tables(names, picks, rows))


if __name__ == "__main__":
    main()
