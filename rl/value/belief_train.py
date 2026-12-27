#!/usr/bin/env python3
r"""Train the belief net: who (left, partner, right) holds each unseen card.

Scored against the uniform re-deal (cards in proportion to hand sizes).

With --structure the net also predicts what the per-card marginals miss
(rl/README.md, "Belief net"), from the same true holders: per other seat
whether it holds a four-of-a-kind bomb, whether it holds a straight-flush
bomb, and how many high cards (Aces, Phoenix, Dragon: 0..6) it holds. These
STRUCTURE outputs follow the 168 marginals, so a reader of the marginals
alone (Dart ``BeliefModel``) keeps working.

  rl/.venv/bin/python -m rl.value.belief_train --data='rl/outputs/belief/*.npz' \
      --output=rl/outputs/belief/belief.safetensors

--arch=transformer reads the round's moves too (``belief_transformer.py``; rows of ``value_data --moves``).
On the CPU it trains ~15 % faster when malloc keeps a step's memory for the next one:

  export MALLOC_TOP_PAD_=1000000000 MALLOC_MMAP_THRESHOLD_=2000000000 MALLOC_TRIM_THRESHOLD_=8000000000
"""

from __future__ import annotations

import argparse
import math
import time
from pathlib import Path
from typing import TYPE_CHECKING, cast

import torch

from rl.common.qnet import QNetwork, select_device
from rl.common.training import Objective, Schedule, fit, load_rows
from rl.schema import SPEC, STATE_FEATURE_COUNT
from rl.value.belief_transformer import BeliefTransformer, export_belief, load_belief

if TYPE_CHECKING:
    from torch import nn

SEATS = SPEC.group("seats").offset
OUTPUTS = 56 * 3
type Rows = dict[str, torch.Tensor]
EVAL_CHUNK = 8192
# Structure heads (--structure), after the marginals: four-of-a-kind (3
# logits, one per seat), straight flush (3), high-card count (3 x 7 logits).
HIGH_SLOTS = (12, 25, 38, 51, 54, 55)  # the four Aces, Phoenix, Dragon
HIGH_CLASSES = len(HIGH_SLOTS) + 1
STRUCTURE = 3 + 3 + 3 * HIGH_CLASSES


def baseline_logp(s: torch.Tensor) -> torch.Tensor:
    """Return log P(holder) of the uniform re-deal."""
    counts = torch.stack([s[:, SEATS + 9 * k] * 14 for k in range(3)], 1).clamp_min(0)
    p = counts / counts.sum(1, keepdim=True).clamp_min(1e-6)
    return torch.log(p.clamp_min(1e-6))[:, None, :].expand(-1, 56, -1)


def unknown(rows: Rows, index: torch.Tensor | slice = slice(None)) -> torch.Tensor:
    """Return the true holders of the rows' unseen cards but the ones the decider passed (-1), which it knows."""
    h = rows["h"][index]
    return h.masked_fill(rows["t"][index] < -1, -1) if "t" in rows else h


def nll(logits: torch.Tensor, h: torch.Tensor) -> tuple[torch.Tensor, int]:
    """Return the summed NLL of the unseen cards' true holders, and their count (the first 168 outputs)."""
    mask = h >= 0
    lp = torch.log_softmax(logits[:, :OUTPUTS].reshape(-1, 56, 3), -1)
    picked = lp.gather(-1, h.clamp_min(0).long().unsqueeze(-1)).squeeze(-1)
    return -(picked * mask).sum(), int(mask.sum())


def structure_labels(h: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return per seat (N, 3): holds four of a kind, holds a straight flush, high cards held.

    From the true holders ``h`` (N, 56) alone: slot = colour x 13 + rank - 2 for
    the suited cards, so a seat's bombs are among the cards ``h`` gives it.
    """
    suited = h[:, :52].long().view(-1, 4, 13)
    four, flush, high = [], [], []
    for k in range(3):
        held = suited == k
        four.append(held.all(1).any(1))
        run = held[..., :9].clone()
        for d in range(1, 5):
            run &= held[..., d : d + 9]
        flush.append(run.flatten(1).any(1))
        high.append((h[:, list(HIGH_SLOTS)] == k).sum(1))
    return torch.stack(four, 1).float(), torch.stack(flush, 1).float(), torch.stack(high, 1)


def structure_loss(out: torch.Tensor, h: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return the summed bomb BCE (6 per row), high-count CE (3 per row) and squared count error of ``out``."""
    four, flush, high = structure_labels(h)
    head = out[:, OUTPUTS:]
    bce = torch.nn.functional.binary_cross_entropy_with_logits(
        head[:, :6], torch.cat([four, flush], 1), reduction="sum"
    )
    logits = head[:, 6:].reshape(-1, 3, HIGH_CLASSES)
    ce = torch.nn.functional.cross_entropy(logits.reshape(-1, HIGH_CLASSES), high.reshape(-1), reduction="sum")
    expected = (torch.softmax(logits, -1) * torch.arange(HIGH_CLASSES, device=out.device)).sum(-1)
    return bce, ce, ((expected - high) ** 2).sum()


def held_out_structure(out: torch.Tensor, h: torch.Tensor) -> str:
    """Return the structure heads' held-out scores, next to the label base rates."""
    bce = ce = se = 0.0
    for i in range(0, len(h), EVAL_CHUNK):
        b, c, e = structure_loss(out[i : i + EVAL_CHUNK], h[i : i + EVAL_CHUNK])
        bce, ce, se = bce + float(b), ce + float(c), se + float(e)
    n = len(h)
    four, flush, high = structure_labels(h)
    rate = torch.cat([four, flush], 1).mean(0).clamp(1e-6, 1 - 1e-6)
    base_bce = float(-(rate * rate.log() + (1 - rate) * (1 - rate).log()).sum()) / 6
    freq = torch.stack([torch.bincount(high[:, k], minlength=HIGH_CLASSES) for k in range(3)]).float() / n
    base_ce = float(-(freq * freq.clamp_min(1e-9).log()).sum()) / 3
    return (
        f"bombs {bce / (6 * n):.4f} nats (base rate {base_bce:.4f}), "
        f"high cards {ce / (3 * n):.4f} nats (base rate {base_ce:.4f}, rmse {math.sqrt(se / (3 * n)):.3f})"
    )


def widen_outputs(model: QNetwork, outputs: int) -> QNetwork:
    """Return ``model`` with ``outputs`` outputs: the first ones kept, new ones starting at 0."""
    last = model.net[-1]
    if not isinstance(last, torch.nn.Linear):
        msg = "the belief net must end in a linear layer"
        raise TypeError(msg)
    if last.out_features == outputs:
        return model
    if last.out_features > outputs:
        msg = f"the net has {last.out_features} outputs, more than {outputs}"
        raise SystemExit(msg)
    wide = torch.nn.Linear(last.in_features, outputs).to(last.weight.device)
    with torch.no_grad():
        wide.weight.zero_()
        wide.bias.zero_()
        wide.weight[: last.out_features] = last.weight
        wide.bias[: last.out_features] = last.bias
    model.net[-1] = wide
    return model


def predict(net: nn.Module, rows: Rows, index: torch.Tensor) -> torch.Tensor:
    """Return the outputs of ``net`` (an MLP, or a transformer that reads the moves too) for the rows at ``index``."""
    s = rows["s"][index].float()
    if not isinstance(net, BeliefTransformer):
        return cast("torch.Tensor", net(s))
    with torch.autocast(s.device.type, torch.bfloat16):
        return cast("torch.Tensor", net(s, rows["t"][index], rows["q"][index]))


def outputs(net: nn.Module, rows: Rows) -> torch.Tensor:
    """Return the outputs of ``net`` for all ``rows``."""
    with torch.no_grad():
        chunks = torch.arange(len(rows["h"]), device=rows["h"].device).split(EVAL_CHUNK)
        return torch.cat([predict(net, rows, chunk) for chunk in chunks])


def held_out_nll(out: torch.Tensor, h: torch.Tensor) -> float:
    """Return nats per unseen card of the logits ``out``."""
    total, n = nll(out, h)
    return float(total) / n


def starting_net(args: argparse.Namespace) -> nn.Module:
    """Return the net to train: ``--init``, or a new one of ``--arch``."""
    if args.init:
        net = load_belief(Path(args.init))
    elif args.arch == "transformer":
        net = BeliefTransformer(STRUCTURE, args.dim, args.layers)
    else:
        net = QNetwork(STATE_FEATURE_COUNT, [int(x) for x in args.hidden.split(",")], OUTPUTS)
    if args.structure > 0 and isinstance(net, QNetwork):
        net = widen_outputs(net, OUTPUTS + STRUCTURE)
    return net


def main() -> None:
    """Train and export the belief net."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--arch", choices=("mlp", "transformer"), default="mlp")
    p.add_argument("--hidden", default="512,256", help="mlp")
    p.add_argument("--dim", type=int, default=128, help="transformer")
    p.add_argument("--layers", type=int, default=4, help="transformer")
    p.add_argument("--epochs", type=int, default=6)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--batch", type=int, default=1024)
    p.add_argument("--val-files", type=int, default=2)
    p.add_argument("--init", default="", help="start from this belief net (e.g. resume from --output)")
    p.add_argument("--compare", default="", help="also score this belief net on the held-out rows")
    p.add_argument(
        "--structure",
        type=float,
        default=0.0,
        help="weight of the structure heads (bombs, high cards per seat) in the loss; 0: no heads",
    )
    args = p.parse_args()
    device = select_device()
    # s stays float16 until each batch: 10 M rows are 7.5 GB.
    nfiles, tr, va = load_rows(args.data, "shtq" if args.arch == "transformer" else "sh", args.val_files, device)
    print(f"{nfiles} files: {len(tr['h'])} train / {len(va['h'])} held-out positions", flush=True)
    base = held_out_nll(baseline_logp(va["s"].float()).flatten(1), unknown(va))
    print(f"uniform re-deal: {base:.4f} nats per unseen card (3-way uniform {math.log(3):.4f})", flush=True)
    if args.compare:
        v = held_out_nll(outputs(load_belief(Path(args.compare)).to(device), va), unknown(va))
        print(f"{args.compare}: {v:.4f} nats per unseen card ({100 * (1 - v / base):.1f} % below the uniform re-deal)")
    model = starting_net(args).to(device)
    weight = float(args.structure)

    def loss(idx: torch.Tensor) -> torch.Tensor:
        out = predict(model, tr, idx)
        total, n = nll(out, unknown(tr, idx))
        if weight <= 0:
            return total / max(1, n)
        bce, ce, _ = structure_loss(out, tr["h"][idx])
        return total / max(1, n) + weight * (bce / 6 + ce / 3) / len(idx)

    t0 = time.time()

    def evaluate(net: nn.Module, epoch: int) -> float:
        out = outputs(net, va)
        v = held_out_nll(out, unknown(va))
        print(
            f"  epoch {epoch + 1}: held-out {v:.4f} nats per unseen card ({100 * (1 - v / base):.1f} % below "
            f"the uniform re-deal) [{time.time() - t0:.0f}s]",
            flush=True,
        )
        if args.structure > 0:
            print(f"    structure: {held_out_structure(out, va['h'])}", flush=True)
        return v

    def save(net: nn.Module) -> None:
        export_belief(
            net,
            Path(args.output),
            metadata={
                "algorithm": "belief",
                "outputs": "56x3 logits: card slot x (left, partner, right)"
                + (
                    "; then per seat (left, partner, right): four-of-a-kind logit x3, straight-flush logit x3, "
                    f"high-card count (Aces, Phoenix, Dragon) 0..{HIGH_CLASSES - 1} logits x3"
                    if args.structure > 0
                    else ""
                ),
            },
        )

    best = fit(
        model,
        torch.arange(len(tr["h"]), device=device),
        # A net trained before needs no long warm-up.
        Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr, pct_start=0.05 if args.init else 0.3),
        Objective(loss=loss, evaluate=evaluate, on_best=save),
    )
    print(f"saved {args.output} (held-out {best:.4f} nats, uniform re-deal {base:.4f})")


if __name__ == "__main__":
    main()
