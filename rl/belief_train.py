#!/usr/bin/env python3
"""Train the belief net: who (left, partner, right) holds each unseen card.

Scored against the uniform re-deal (cards in proportion to hand sizes).

  rl/.venv/bin/python rl/belief_train.py --data='rl/outputs/belief/*.npz' --output=rl/outputs/belief/belief.safetensors
"""

from __future__ import annotations

import argparse
import math
import time
from pathlib import Path
from typing import TYPE_CHECKING

import torch

from qnet import QNetwork, export_safetensors, load_mlp, select_device
from schema import SPEC, STATE_FEATURE_COUNT
from training import Objective, Schedule, fit, load_rows

if TYPE_CHECKING:
    from collections.abc import Callable

SEATS = SPEC.group("seats").offset
OUTPUTS = 56 * 3
EVAL_CHUNK = 8192


def baseline_logp(s: torch.Tensor) -> torch.Tensor:
    """Return log P(holder) of the uniform re-deal."""
    counts = torch.stack([s[:, SEATS + 9 * k] * 14 for k in range(3)], 1).clamp_min(0)
    p = counts / counts.sum(1, keepdim=True).clamp_min(1e-6)
    return torch.log(p.clamp_min(1e-6))[:, None, :].expand(-1, 56, -1)


def nll(logits: torch.Tensor, h: torch.Tensor) -> tuple[torch.Tensor, int]:
    """Return the summed NLL of the unseen cards' true holders, and their count."""
    mask = h >= 0
    lp = torch.log_softmax(logits.view(-1, 56, 3), -1)
    picked = lp.gather(-1, h.clamp_min(0).long().unsqueeze(-1)).squeeze(-1)
    return -(picked * mask).sum(), int(mask.sum())


def held_out_nll(predict: Callable[[torch.Tensor], torch.Tensor], s: torch.Tensor, h: torch.Tensor) -> float:
    """Return nats per unseen card of ``predict``."""
    total, n = 0.0, 0
    for i in range(0, len(h), EVAL_CHUNK):
        loss, k = nll(predict(s[i : i + EVAL_CHUNK].float()), h[i : i + EVAL_CHUNK])
        total += float(loss)
        n += k
    return total / n


def main() -> None:
    """Train and export the belief net."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--hidden", default="512,256")
    p.add_argument("--epochs", type=int, default=6)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--batch", type=int, default=1024)
    p.add_argument("--val-files", type=int, default=2)
    p.add_argument("--init", default="", help="start from this belief net (e.g. resume from --output)")
    p.add_argument("--compare", default="", help="also score this belief net on the held-out rows")
    args = p.parse_args()
    device = select_device()
    # s stays float16 until each batch: 10 M rows are 7.5 GB.
    nfiles, tr, va = load_rows(args.data, "sh", args.val_files, device)
    print(f"{nfiles} files: {len(tr['h'])} train / {len(va['h'])} held-out positions", flush=True)
    base = held_out_nll(baseline_logp, va["s"], va["h"])
    print(f"uniform re-deal: {base:.4f} nats per unseen card (3-way uniform {math.log(3):.4f})", flush=True)
    if args.compare:
        other = load_mlp(Path(args.compare)).to(device).eval()
        with torch.no_grad():
            v = held_out_nll(other, va["s"], va["h"])
        print(f"{args.compare}: {v:.4f} nats per unseen card ({100 * (1 - v / base):.1f} % below the uniform re-deal)")
    if args.init:
        model = load_mlp(Path(args.init)).to(device)
    else:
        model = QNetwork(STATE_FEATURE_COUNT, [int(x) for x in args.hidden.split(",")], OUTPUTS).to(device)

    def loss(idx: torch.Tensor) -> torch.Tensor:
        total, n = nll(model(tr["s"][idx].float()), tr["h"][idx])
        return total / max(1, n)

    t0 = time.time()

    def evaluate(net: QNetwork, epoch: int) -> float:
        v = held_out_nll(net, va["s"], va["h"])
        print(
            f"  epoch {epoch + 1}: held-out {v:.4f} nats per unseen card ({100 * (1 - v / base):.1f} % below "
            f"the uniform re-deal) [{time.time() - t0:.0f}s]",
            flush=True,
        )
        return v

    def save(net: QNetwork) -> None:
        export_safetensors(
            net,
            Path(args.output),
            metadata={"algorithm": "belief", "outputs": "56x3 logits: card slot x (left, partner, right)"},
        )

    best = fit(
        model,
        torch.arange(len(tr["h"]), device=device),
        Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr),
        Objective(loss=loss, evaluate=evaluate, on_best=save),
    )
    print(f"saved {args.output} (held-out {best:.4f} nats, uniform re-deal {base:.4f})")


if __name__ == "__main__":
    main()
