#!/usr/bin/env python3
"""Train the schupf (card passing) value net on bc-jsonl schupf rows (``--schupf-epsilon=p`` data).

x = hand bitmap, one-hot left / partner / right card, call context (Dart ``NnSchupfStrategy``);
y = round point difference / 100.

  rl/.venv/bin/python -m rl.schupf_calls.schupf_train --jsonl=data.jsonl --output=rl/outputs/schupf_net.safetensors
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

import numpy as np
import torch

from rl.common.oracle import fit_baseline, oracle_onehot
from rl.common.qnet import QNetwork, export_safetensors, select_device
from rl.common.training import Recipe, regress
from rl.schema import SPEC

SCALE = 100.0


def export(model: QNetwork, path: Path, *, val_mse: float, n: int) -> None:
    """Write a schupf net (round point difference) for Dart."""
    export_safetensors(
        model,
        path,
        target_std=SCALE,
        metadata={
            "kind": "schupf_value",
            "target": "round_points_diff",
            "val_mse": f"{val_mse:.6f}",
            "training_rows": str(n),
            "schema_version": str(SPEC.version),
        },
    )


HAND, LEFT, PARTNER, RIGHT, CONTEXT, SIZE = 0, 56, 112, 168, 224, 232
CONTEXT_SIZE = 8  # [grand, tichu] for me, partner, left, right


def encode(hand: list[int], passed: tuple[int, int, int], ctx: list[float]) -> np.ndarray:
    """Encode a pass: the hand, the cards to (left, partner, right), the call context."""
    if len(ctx) != CONTEXT_SIZE:
        msg = f"schupf context has {len(ctx)} values, expected {CONTEXT_SIZE}"
        raise ValueError(msg)
    f = np.zeros(SIZE, dtype=np.float32)
    f[[HAND + s for s in hand]] = 1.0
    for offset, card in zip((LEFT, PARTNER, RIGHT), passed, strict=True):
        f[offset + card] = 1.0
    f[CONTEXT : CONTEXT + CONTEXT_SIZE] = ctx
    return f


def load(jsonl: Path) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (x, y, explored, oracle) of the schupf rows whose round finished."""
    rounds: dict[tuple[int, int], tuple[int, int]] = {}
    rows: list[dict[str, Any]] = []
    with jsonl.open("r", encoding="utf-8") as fh:
        for line in fh:
            if '"round_end"' in line:
                r = json.loads(line)
                rounds[int(r["episode"]), int(r["round"])] = (int(r["team_one_round"]), int(r["team_two_round"]))
            elif '"schupf":true' in line:
                rows.append(json.loads(line))
    xs, ys, ex, orc = [], [], [], []
    for r in rows:
        key = (int(r["episode"]), int(r["round"]))
        if key not in rounds:
            continue
        t1, t2 = rounds[key]
        own, opp = (t1, t2) if int(r["team"]) == 0 else (t2, t1)
        xs.append(encode(r["hand"], (r["left"], r["partner"], r["right"]), r["context"]))
        ys.append((own - opp) / SCALE)
        ex.append(bool(r.get("explore", False)))
        orc.append(oracle_onehot(r.get("oracle")))
    if not xs:
        msg = f"no schupf rows with finished rounds in {jsonl}"
        raise ValueError(msg)
    return (
        torch.from_numpy(np.stack(xs)),
        torch.tensor(ys, dtype=torch.float32),
        torch.tensor(ex, dtype=torch.bool),
        torch.from_numpy(np.stack(orc)),
    )


def main() -> None:
    """Train and export the schupf value net."""
    p = argparse.ArgumentParser(description="Train the schupf value net")
    p.add_argument("--jsonl", required=True)
    p.add_argument("--output", default="rl/outputs/schupf_net.safetensors")
    p.add_argument("--hidden", default="128,64")
    p.add_argument("--epochs", type=int, default=30)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--no-oracle", action="store_true", help="Train on raw R (no oracle baseline)")
    args = p.parse_args()
    select_device()

    x, y, explored, orc = load(Path(args.jsonl))
    if not args.no_oracle and bool(orc.any()):
        # Baseline from everything but the pass: my hand, the calls, the other hands.
        xb = torch.cat([x[:, HAND:LEFT], x[:, CONTEXT:SIZE], orc], dim=1)
        y -= fit_baseline(xb, y, seed=args.seed, label="schupf")
    d = float(y[explored].mean() - y[~explored].mean()) * SCALE if explored.any() else float("nan")
    se = (
        float((y[explored].var() / explored.sum() + y[~explored].var() / (~explored).sum()).sqrt()) * SCALE
        if explored.any()
        else float("nan")
    )
    print(
        f"[schupf] rows={x.shape[0]} explored={int(explored.sum())}  "
        f"heuristic beats random perturbation by {-d:+.1f} ± {se:.1f} pts/round"
    )
    recipe = Recipe([int(h) for h in args.hidden.split(",") if h], args.epochs, args.lr, args.seed)
    model, mse = regress(x, y, recipe)
    with torch.no_grad():
        pred = model(x).squeeze(-1)
    gap = float((pred[~explored].mean() - pred[explored].mean()) * SCALE) if explored.any() else 0.0
    print(
        f"[schupf] val_mse={mse:.4f} (var={float(y.var()):.4f})  "
        f"model rates heuristic passes {gap:+.1f} pts above perturbed ones"
    )
    export(model, Path(args.output), val_mse=mse, n=x.shape[0])
    print(f"[schupf] saved {args.output}")


if __name__ == "__main__":
    main()
