#!/usr/bin/env python3
"""Train the value net (Dart ``ValueModel``): the round outcome from the full deal.

Outputs: both teams' points (x --scale), first out (4 logits), double victory (3 logits).

  rl/.venv/bin/python rl/value_train.py --data='rl/outputs/value/*.npz' --output=rl/outputs/value/value.safetensors
"""

from __future__ import annotations

import argparse
import time
from pathlib import Path

import torch
from torch.nn import functional

from qnet import QNetwork, export_safetensors, select_device
from rollout_train import HAND_OFFSET, PLAYED_OFFSET
from schema import STATE_FEATURE_COUNT
from training import Objective, Schedule, fit, load_rows, permute_suit_blocks, random_suit_perms

HOLDERS = 56 * 3
INPUTS = STATE_FEATURE_COUNT + HOLDERS
OUTPUTS = 2 + 4 + 3
EVAL_CHUNK = 8192


def features(s: torch.Tensor, h: torch.Tensor, *, augment: bool = False) -> torch.Tensor:
    """Build state + one-hot holders (Dart ``encodeValueFeatures``), optionally suit-relabelled."""
    s = s.float()
    if augment:
        perms = random_suit_perms(len(s), s.device)
        s = permute_suit_blocks(s, perms, (HAND_OFFSET, PLAYED_OFFSET))
        h = permute_suit_blocks(h, perms, (0,))
    onehot = functional.one_hot(h.long().clamp_min(0), 3).float() * (h >= 0).unsqueeze(-1).float()
    return torch.cat([s, onehot.reshape(len(h), HOLDERS)], 1)


def losses(
    out: torch.Tensor,
    rows: dict[str, torch.Tensor],
    scale: float,
    aux: float,
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (total, points, first-out, double-victory) losses of ``rows``' labels."""
    points = functional.smooth_l1_loss(out[:, :2], rows["y"] / scale)
    first = functional.cross_entropy(out[:, 2:6], rows["f"].long())
    double = functional.cross_entropy(out[:, 6:9], rows["d"].long())
    return points + aux * (first + double), points, first, double


def main() -> None:
    """Train and export the value net."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--hidden", default="512,256,128")
    p.add_argument("--epochs", type=int, default=8)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--batch", type=int, default=1024)
    p.add_argument("--scale", type=float, default=100.0, help="points per output unit")
    p.add_argument("--aux", type=float, default=0.25, help="weight of the first-out and double-victory heads")
    p.add_argument("--no-augment", action="store_true", help="no suit-permutation augmentation")
    p.add_argument("--val-files", type=int, default=1, help="files held out (whole files: whole matches)")
    args = p.parse_args()
    device = select_device()
    # s stays float16 and h int8; features are built per batch.
    nfiles, tr, va = load_rows(args.data, "shyfd", args.val_files, device)
    n_tr, n_va = len(tr["y"]), len(va["y"])
    print(f"{nfiles} files: {n_tr} train / {n_va} held-out positions", flush=True)
    diff_va = va["y"][:, 0] - va["y"][:, 1]
    print(f"held-out round difference: mean {float(diff_va.mean()):.1f}, sd {float(diff_va.std()):.1f} points")

    model = QNetwork(INPUTS, [int(x) for x in args.hidden.split(",")], OUTPUTS).to(device)

    def loss(idx: torch.Tensor) -> torch.Tensor:
        batch = {k: v[idx] for k, v in tr.items()}
        x = features(batch["s"], batch["h"], augment=not args.no_augment)
        return losses(model(x), batch, args.scale, args.aux)[0]

    t0 = time.time()

    def evaluate(net: QNetwork, epoch: int) -> float:
        out = torch.cat(
            [
                net(features(va["s"][i : i + EVAL_CHUNK], va["h"][i : i + EVAL_CHUNK]))
                for i in range(0, n_va, EVAL_CHUNK)
            ]
        )
        total, _, first, double = losses(out, va, args.scale, args.aux)
        rmse = float((((out[:, 0] - out[:, 1]) * args.scale - diff_va) ** 2).mean().sqrt())
        acc = float((out[:, 2:6].argmax(1) == va["f"].long()).float().mean())
        print(
            f"  epoch {epoch + 1}: held-out loss {float(total):.4f}, difference RMSE {rmse:.1f} points, "
            f"first-out CE {float(first):.3f} (acc {100 * acc:.1f} %), double CE {float(double):.3f} "
            f"[{time.time() - t0:.0f}s]",
            flush=True,
        )
        return float(total)

    def save(net: QNetwork) -> None:
        export_safetensors(
            net,
            Path(args.output),
            target_std=args.scale,
            metadata={
                "algorithm": "value",
                "outputs": "us, them (x target_std points); first out (self, left, partner, right); "
                "double victory (us, them, neither)",
            },
        )

    best = fit(
        model,
        torch.arange(n_tr, device=device),
        Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr),
        Objective(loss=loss, evaluate=evaluate, on_best=save),
    )
    print(f"saved {args.output} (held-out loss {best:.4f})")


if __name__ == "__main__":
    main()
