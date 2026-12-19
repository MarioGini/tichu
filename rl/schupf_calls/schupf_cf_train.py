#!/usr/bin/env python3
"""Train the schupf net on exact candidate labels (``headless --schupf-rollout-rate``).

Up to 16 candidate passes per decision (index 0: the bot's own), fitted as per-decision advantages.

  rl/.venv/bin/python -m rl.schupf_calls.schupf_cf_train --jsonl='rl/outputs/schupf/cf_*.jsonl' \
      --output=rl/outputs/schupf/schupf_net.safetensors
"""

from __future__ import annotations

import argparse
import json
from dataclasses import dataclass
from pathlib import Path
from typing import cast

import numpy as np
import torch
from torch import nn

from rl.common.qnet import QNetwork, gather_batch_indices
from rl.common.training import Objective, Schedule, centred, expand, fit, permute_suit_blocks, random_suit_perms
from rl.schupf_calls.call_train import export
from rl.schupf_calls.schupf_train import SIZE, encode

SCALE = 100.0
# The bot's own pass and two alternatives at least.
MIN_CANDIDATES = 3
MARGINS = (5, 10, 20)
PRINT_EVERY = 5


def load(pattern: str) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (candidate features, labels, decision starts) of the comma-separated globs."""
    xs, qs, starts, n = [], [], [0], 0
    for f in sorted(p for pat in pattern.split(",") for p in expand(pat)):
        with f.open(encoding="utf-8") as fh:
            for line in fh:
                if '"schupf_cf"' not in line:
                    continue
                r = json.loads(line)
                keep = [i for i, o in enumerate(r["out"]) if o is not None]
                if len(keep) < MIN_CANDIDATES or 0 not in keep:
                    continue
                keep.remove(0)
                hand, ctx = r["hands"][0], r["context"]
                for i in [0, *keep]:  # the bot's own pass first
                    left, partner, right = r["cands"][i]
                    xs.append(encode(hand, (left, partner, right), ctx))
                    qs.append(r["out"][i][0] / SCALE)
                n += len(keep) + 1
                starts.append(n)
    return (
        torch.from_numpy(np.stack(xs)),
        torch.tensor(qs, dtype=torch.float32),
        torch.tensor(starts, dtype=torch.long),
    )


def permute_suits(x: torch.Tensor, group: torch.Tensor, k: int) -> torch.Tensor:
    """Relabel the suits of a decision's candidates (hand and passed cards) alike."""
    return permute_suit_blocks(x, random_suit_perms(k)[group], (0, 56, 112, 168))


@dataclass(frozen=True)
class Metrics:
    """Held-out metrics, in points per round."""

    gain_vs_own_pass: float
    se: float
    own_vs_mean: float
    agree: float
    margins: dict[int, float]  # gain when deviating only past this margin


@torch.no_grad()
def evaluate(model: nn.Module, data: tuple[torch.Tensor, torch.Tensor, torch.Tensor], idx: torch.Tensor) -> Metrics:
    """Score the net's picks on decisions ``idx`` against the bot's own pass."""
    x, q, starts = data
    rows, group, offset = gather_batch_indices(idx, starts)
    out = cast("torch.Tensor", model(x[rows])).squeeze(-1)
    k = int(idx.numel())
    best = torch.full((k,), float("-inf")).scatter_reduce(0, group, out, reduce="amax")
    pick = out >= best[group] - 1e-9
    chosen = torch.zeros(k).scatter_add_(0, group, q[rows] * pick) / torch.zeros(k).scatter_add_(0, group, pick.float())
    own = q[starts[idx]]
    mean = torch.zeros(k).scatter_add_(0, group, q[rows]) / (starts[idx + 1] - starts[idx]).float()
    g = (chosen - own) * SCALE
    lead = (best - out[offset]) * SCALE
    return Metrics(
        gain_vs_own_pass=float(g.mean()),
        se=float(g.std() / np.sqrt(k)),
        own_vs_mean=float((own - mean).mean() * SCALE),
        agree=float(pick[offset].float().mean()),
        margins={m: float(torch.where(lead > m, chosen - own, torch.zeros_like(own)).mean() * SCALE) for m in MARGINS},
    )


def main() -> None:
    """Train and export the schupf net."""
    p = argparse.ArgumentParser(description="Schupf net on exact candidate labels")
    p.add_argument("--jsonl", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--hidden", default="256,128")
    p.add_argument("--epochs", type=int, default=30)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--batch-decisions", type=int, default=256)
    p.add_argument("--val-fraction", type=float, default=0.15)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--weight-decay", type=float, default=1e-4)
    args = p.parse_args()
    torch.manual_seed(args.seed)
    data = load(args.jsonl)
    x, q, starts = data
    d = starts.numel() - 1
    print(f"schupf decisions {d}, candidate rows {x.shape[0]}", flush=True)
    perm = torch.from_numpy(np.random.default_rng(args.seed).permutation(d))
    nv = int(d * args.val_fraction)
    val, tr = perm[:nv], perm[nv:]
    model = QNetwork(SIZE, [int(h) for h in args.hidden.split(",")])

    def loss(idx: torch.Tensor) -> torch.Tensor:
        rows, group, _ = gather_batch_indices(idx, starts)
        k = int(idx.numel())
        out = model(permute_suits(x[rows], group, k)).squeeze(-1)
        return nn.functional.huber_loss(centred(out, group, k), centred(q[rows], group, k), delta=2.0)

    last: list[Metrics] = []

    def evaluate_epoch(net: QNetwork, epoch: int) -> float:
        m = evaluate(net, data, val)
        last[:] = [m]
        if epoch % PRINT_EVERY == PRINT_EVERY - 1 or epoch == args.epochs - 1:
            print(
                f"  epoch {epoch + 1}: held-out gain over the bot's own pass {m.gain_vs_own_pass:+.1f} ± {m.se:.1f} "
                f"pts/round, agrees {100 * m.agree:.0f}%, with margin 5/10/20: "
                + "/".join(f"{v:+.1f}" for v in m.margins.values()),
                flush=True,
            )
        return -m.gain_vs_own_pass

    best = -fit(
        model,
        tr,
        Schedule(epochs=args.epochs, batch=args.batch_decisions, lr=args.lr, weight_decay=args.weight_decay),
        Objective(loss=loss, evaluate=evaluate_epoch),
    )
    export(model, Path(args.output), kind="schupf_value", val_mse=0.0, n=x.shape[0])
    print(
        f"saved {args.output} (best held-out gain {best:+.1f} pts/round; own pass vs average candidate "
        f"{last[0].own_vs_mean:+.1f})"
    )


if __name__ == "__main__":
    main()
