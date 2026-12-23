#!/usr/bin/env python3
r"""Train the shipped schupf net (Dart ``SchupfNet``): it learns to pass the cards another bot passed.

Rows come straight from recorded games (``rl/data/match_records.py``; the store's run ``mix-v1`` has TichuBot's):
the dealt hand, who had called by then and the three cards passed, of every seat ``--ai`` plays.
The net scores each card for left, partner and right. Dart takes the best card for each in that order, so the
loss is the cross-entropy of each choice among the cards still in the hand. No suit augmentation: TichuBot's passes
depend on the suits, and with relabelled ones the net matched far fewer of them.

  rl/.venv/bin/python -m rl.data.training_data_store download --run=mix-v1 --dest=rl/outputs/mix/records
  rl/.venv/bin/python -m rl.schupf_calls.schupf_clone --records='rl/outputs/mix/records/*.games.jsonl.xz' \
      --compare=assets/bots/tichu_schupf_net.safetensors --output=rl/outputs/schupf_clone.safetensors
"""

from __future__ import annotations

import argparse
import json
import lzma
import multiprocessing as mp
import time
from dataclasses import dataclass
from functools import partial
from pathlib import Path
from typing import cast

import numpy as np
import torch
from torch.nn import functional

from rl.common.qnet import QNetwork, export_safetensors, load_mlp, select_device
from rl.common.training import Objective, Schedule, expand, fit
from rl.common.transformer import CARDS, RANKS, SUITS

SEATS = 4
SLOTS = 3  # left, partner, right
HAND = 14
COPIES = (2, 3, 4)  # per rank: does the hand hold at least so many
INPUTS = CARDS + SEATS + len(COPIES) * RANKS  # Dart SchupfNet.inputs
OUTPUTS = SLOTS * CARDS
EVAL_CHUNK = 65536
MIN_FILES = 2  # one trains, one is held out


@dataclass
class Passes:
    """Schupf decisions."""

    hand: torch.Tensor  # (N, HAND) long card slots
    calls: torch.Tensor  # (N, SEATS) float, 1: me, left, partner, right called (Grand) Tichu
    passed: torch.Tensor  # (N, SLOTS) long card slots to left, partner, right

    def at(self, idx: torch.Tensor) -> Passes:
        """Return the decisions ``idx``."""
        return Passes(self.hand[idx], self.calls[idx], self.passed[idx])

    def to(self, device: torch.device) -> Passes:
        """Return the rows on ``device``."""
        return Passes(self.hand.to(device), self.calls.to(device), self.passed.to(device))


def round_rows(record: dict[str, object], ai: str) -> list[list[int]]:
    """Return a row (hand, calls, passed) per seat of a game record that ``ai`` (a spec's start) plays."""
    deal = cast("list[list[int]]", record["deal"])
    ais = cast("list[str]", record["ais"])
    called = [0] * SEATS
    rows = []
    for action in cast("list[list[int | str]]", record["actions"]):
        seat, code = int(action[0]), action[1]
        if code in {"t", "G"} or (code == "g" and action[2] == 1):
            called[seat] = 1
        elif code == "s":
            if ais[seat].startswith(ai):
                rows.append(
                    [*deal[seat], *(called[(seat + k) % SEATS] for k in range(SEATS)), *(int(c) for c in action[2:])]
                )
        elif code == "p":
            break
    return rows


def read_records(path: Path, ai: str) -> np.ndarray:
    """Return the rows of one records file."""
    with lzma.open(path, "rt", encoding="utf-8") as f:
        rows = [row for line in f if '"game_record"' in line for row in round_rows(json.loads(line), ai)]
    return np.asarray(rows, np.int8).reshape(-1, HAND + SEATS + SLOTS)


def as_passes(rows: np.ndarray) -> Passes:
    """Split rows into their columns."""
    t = torch.from_numpy(rows)
    return Passes(t[:, :HAND].long(), t[:, HAND : HAND + SEATS].float(), t[:, HAND + SEATS :].long())


def features(hand: torch.Tensor, calls: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the net's inputs (Dart ``SchupfNet.features``) and the hands as bitmaps (N, CARDS)."""
    held = torch.zeros(len(hand), CARDS, device=hand.device).scatter_(1, hand, 1.0)
    counts = held[:, : SUITS * RANKS].view(-1, SUITS, RANKS).sum(1)
    return torch.cat([held, calls, *((counts >= n).float() for n in COPIES)], 1), held


def scores(net: QNetwork, p: Passes) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the net's scores (n, SLOTS, CARDS) of the decisions and the hands' bitmaps."""
    x, held = features(p.hand, p.calls)
    return cast("torch.Tensor", net(x)).view(-1, SLOTS, CARDS), held


def loss(net: QNetwork, p: Passes) -> torch.Tensor:
    """Return the mean over the decisions of the three choices' summed cross-entropy."""
    z, held = scores(net, p)
    total = torch.zeros((), device=z.device)
    for slot in range(SLOTS):
        card = p.passed[:, slot]
        total += functional.cross_entropy(z[:, slot].masked_fill(held == 0, float("-inf")), card)
        held = held.scatter(1, card[:, None], 0.0)
    return total


def choose(z: torch.Tensor, held: torch.Tensor) -> torch.Tensor:
    """Return the cards passed (n, SLOTS), as Dart picks them: the best for each in turn, each card once."""
    out = []
    for slot in range(SLOTS):
        card = z[:, slot].masked_fill(held == 0, float("-inf")).argmax(1)
        held = held.scatter(1, card[:, None], 0.0)
        out.append(card)
    return torch.stack(out, 1)


def rank_of(card: torch.Tensor) -> torch.Tensor:
    """Return what tells cards apart whatever their suit: the rank, the specials each their own."""
    return torch.where(card < SUITS * RANKS, card % RANKS, card)


@torch.no_grad()
def agreement(net: QNetwork, p: Passes) -> tuple[float, list[float], float]:
    """Return the mean loss, the share of the same ranks to left, partner and right, and of all three at once."""
    total, same = 0.0, []
    for idx in torch.arange(len(p.hand), device=p.hand.device).split(EVAL_CHUNK):
        part = p.at(idx)
        total += float(loss(net, part)) * len(idx)
        same.append(rank_of(choose(*scores(net, part))) == rank_of(part.passed))
    hit = torch.cat(same)
    left, partner, right = (float(x) for x in hit.float().mean(0))
    return total / len(hit), [left, partner, right], float(hit.all(1).float().mean())


def describe(result: tuple[float, list[float], float]) -> str:
    """Format :func:`agreement`."""
    nll, (left, partner, right), every = result
    return f"nll {nll:.4f}, same rank to left {left:.1%} partner {partner:.1%} right {right:.1%}, all three {every:.1%}"


def main() -> None:
    """Train and export the schupf net."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--records", required=True, help="glob of recorded games (*.games.jsonl.xz)")
    p.add_argument("--ai", default="tichubot", help="learn from the seats whose AI spec starts with this")
    p.add_argument("--output", required=True)
    p.add_argument("--compare", default="", help="also score this schupf net on the held-out rows")
    p.add_argument("--hidden", default="256,256")
    p.add_argument("--epochs", type=int, default=30)
    p.add_argument("--batch", type=int, default=2048)
    p.add_argument("--lr", type=float, default=2e-3)
    p.add_argument("--val-files", type=int, default=20, help="files held out (whole files: whole matches)")
    p.add_argument("--seed", type=int, default=0)
    args = p.parse_args()
    device = select_device()
    torch.manual_seed(args.seed)
    t0 = time.time()
    files = expand(args.records)
    if len(files) < MIN_FILES:
        p.error(f"--records needs at least {MIN_FILES} files (one is held out)")
    with mp.Pool() as pool:
        parts = pool.map(partial(read_records, ai=args.ai), files)
    n_val = min(args.val_files, len(files) - 1)
    va, tr = (as_passes(np.concatenate(x)).to(device) for x in (parts[:n_val], parts[n_val:]))
    if not len(va.hand) or not len(tr.hand):
        p.error(f"too few schupfs of {args.ai} in {len(files)} files")
    print(f"{len(files)} files: {len(tr.hand)} train / {len(va.hand)} held-out [{time.time() - t0:.0f}s]", flush=True)
    if args.compare:
        print(f"  {args.compare}: {describe(agreement(load_mlp(Path(args.compare)).to(device), va))}", flush=True)
    net = QNetwork(INPUTS, [int(h) for h in args.hidden.split(",")], OUTPUTS).to(device)

    def evaluate(model: QNetwork, epoch: int) -> float:
        result = agreement(model, va)
        print(f"  epoch {epoch + 1}: {describe(result)} [{time.time() - t0:.0f}s]", flush=True)
        return result[0]

    fit(
        net,
        torch.arange(len(tr.hand), device=device),
        Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr),
        Objective(
            loss=lambda idx: loss(net, tr.at(idx)),
            evaluate=evaluate,
            on_best=lambda model: export_safetensors(model, Path(args.output), metadata={"kind": "schupf_net"}),
        ),
    )
    print(f"saved {args.output}")


if __name__ == "__main__":
    main()
