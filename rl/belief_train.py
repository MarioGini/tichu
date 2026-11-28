#!/usr/bin/env python3
"""Train the card-location (belief) model: who holds each unseen card.

Input: the decider's state features. Output: 56 x 3 logits (card slot x
left opponent / partner / right opponent); the loss is the cross entropy
over the three holders for every card the decider cannot see. Reported
against the uniform re-deal the endgame search uses today (a card is with
each other player in proportion to the cards that player still holds).

  rl/.venv/bin/python rl/belief_train.py --data='rl/outputs/belief/*.npz' \\
      --output=rl/outputs/belief/belief.safetensors
"""

from __future__ import annotations

import argparse
import math
import time
from pathlib import Path

import torch

from qnet import QNetwork, export_safetensors, select_device
from schema import SPEC, STATE_FEATURE_COUNT
from training import fit, load_rows

SEATS = SPEC.group("seats").offset
OUTPUTS = 56 * 3


def baseline_logp(s: torch.Tensor) -> torch.Tensor:
    """log P(holder) of the uniform re-deal: proportional to hand sizes."""
    counts = torch.stack([s[:, SEATS + 9 * k] * 14 for k in range(3)], 1).clamp_min(0)
    p = counts / counts.sum(1, keepdim=True).clamp_min(1e-6)
    return torch.log(p.clamp_min(1e-6))[:, None, :].expand(-1, 56, -1)


def nll(logits: torch.Tensor, h: torch.Tensor) -> tuple[torch.Tensor, int]:
    """Summed negative log-likelihood of the true holders of the unseen
    cards, and their count. ``logits`` (N, 56 * 3) or (N, 56, 3)."""
    mask = h >= 0
    lp = torch.log_softmax(logits.view(-1, 56, 3), -1)
    picked = lp.gather(-1, h.clamp_min(0).long().unsqueeze(-1)).squeeze(-1)
    return -(picked * mask).sum(), int(mask.sum())


def held_out_nll(predict, s: torch.Tensor, h: torch.Tensor) -> float:
    """Nats per unseen card of ``predict`` (float states -> logits), in chunks."""
    total, n = 0.0, 0
    for i in range(0, len(h), 8192):
        loss, k = nll(predict(s[i : i + 8192].float()), h[i : i + 8192])
        total += float(loss)
        n += k
    return total / n


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--hidden", default="512,256")
    p.add_argument("--epochs", type=int, default=6)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--batch", type=int, default=1024)
    p.add_argument("--val-files", type=int, default=2)
    args = p.parse_args()
    device = select_device()
    # s stays float16 (as stored) and is cast per batch: 10 M rows are
    # 7.5 GB in float16, twice that in float32.
    nfiles, tr, va = load_rows(args.data, "sh", args.val_files, device)
    print(f"{nfiles} files: {len(tr['h'])} train / {len(va['h'])} held-out positions", flush=True)
    base = held_out_nll(baseline_logp, va["s"], va["h"])
    print(f"uniform re-deal: {base:.4f} nats per unseen card (3-way uniform {math.log(3):.4f})", flush=True)
    model = QNetwork(STATE_FEATURE_COUNT, [int(x) for x in args.hidden.split(",")], OUTPUTS).to(device)

    def loss(idx: torch.Tensor) -> torch.Tensor:
        total, n = nll(model(tr["s"][idx].float()), tr["h"][idx])
        return total / max(1, n)

    t0 = time.time()

    def evaluate(net: torch.nn.Module, epoch: int) -> float:
        v = held_out_nll(net, va["s"], va["h"])
        print(f"  epoch {epoch + 1}: held-out {v:.4f} nats per unseen card ({100 * (1 - v / base):.1f} % below "
              f"the uniform re-deal) [{time.time() - t0:.0f}s]", flush=True)
        return v

    def save(net: torch.nn.Module) -> None:
        export_safetensors(net, Path(args.output),
                           metadata={"algorithm": "belief", "outputs": "56x3 logits: card slot x (left, partner, right)"})

    best = fit(model, torch.arange(len(tr["h"]), device=device), epochs=args.epochs, batch=args.batch, lr=args.lr,
               loss=loss, evaluate=evaluate, on_best=save)
    print(f"saved {args.output} (held-out {best:.4f} nats, uniform re-deal {base:.4f})")


if __name__ == "__main__":
    main()
