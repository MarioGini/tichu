#!/usr/bin/env python3
r"""Improve a schupf net on what its own passes were worth, played out by our bot.

``headless --schupf-net=NET --schupf-rollout-rate=1`` draws several passes per
hand from the net and plays each out on the same deal. The tuned net moves its
probability among those passes towards the ones that scored more, and pays for
moving away from the starting net where the results do not justify it.

  rl/.venv/bin/python -m rl.schupf_calls.schupf_net_tune --init=NET \
      --jsonl='rl/outputs/schupf_net/tune/*.jsonl' --output=rl/outputs/schupf_net/tuned.safetensors
"""

from __future__ import annotations

import argparse
import copy
import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch

from rl.common.qnet import QNetwork, export_safetensors, load_mlp, select_device
from rl.common.training import Objective, Schedule, expand, fit, random_suit_perms
from rl.schupf_calls.schupf_net_train import DECK, RANKS, SLOTS, SUITS, features, picks, slot_log_probs

POINTS = 100.0
# The labels' context: Grand Tichu and Tichu called by me, partner, left, right; the net's order is by seat.
CONTEXT_SEATS = (0, 2, 1, 3)
IMPOSSIBLE = -1e9


@dataclass(frozen=True)
class Played:
    """Hands, calls, the passes tried (positions in the hand; the bot's own first) and their round points."""

    cards: torch.Tensor  # [n, 14]
    called: torch.Tensor  # [n, 4]
    passes: torch.Tensor  # [n, k, 3]
    points: torch.Tensor  # [n, k], in POINTS
    tried: torch.Tensor  # [n, k]: False for padding


def load_played(pattern: str) -> Played:
    """Read the label rows of the files matching ``pattern``."""
    cards, called, passes, points = [], [], [], []
    for path in expand(pattern):
        with path.open(encoding="utf-8") as fh:
            for line in fh:
                if '"schupf_cf"' not in line:
                    continue
                row = json.loads(line)
                if None in row["out"]:
                    continue
                hand = sorted(row["hands"][0])
                cards.append(hand)
                called.append([float(any(row["context"][2 * s : 2 * s + 2])) for s in CONTEXT_SEATS])
                passes.append([[hand.index(c) for c in cand] for cand in row["cands"]])
                points.append([o[0] / POINTS for o in row["out"]])
    if not cards:
        msg = f"no schupf labels in {pattern}"
        raise SystemExit(msg)
    width = max(map(len, points))
    return Played(
        torch.tensor(cards),
        torch.tensor(called),
        torch.tensor([p + [[0, 1, 2]] * (width - len(p)) for p in passes]),
        torch.tensor([p + [0.0] * (width - len(p)) for p in points]),
        torch.tensor([[i < len(p) for i in range(width)] for p in points]),
    )


def load_values(pattern: str) -> Played:
    """Read the rows ``schupf_value`` wrote to the files matching ``pattern``."""
    files = [np.load(f) for f in expand(pattern)]
    cards, called, passes, points = (
        torch.from_numpy(np.concatenate([f[k] for f in files])) for k in ("cards", "called", "passes", "points")
    )
    return Played(
        cards.long(), called.float(), passes.long(), points / POINTS, torch.ones_like(points, dtype=torch.bool)
    )


def permute_suits(cards: torch.Tensor) -> torch.Tensor:
    """Relabel each hand's suits at random (the cards keep their place in the hand)."""
    perms = random_suit_perms(cards.shape[0], cards.device)
    normal = cards < SUITS * RANKS
    suits = perms.gather(1, (cards // RANKS).clamp(max=SUITS - 1))
    return torch.where(normal, suits * RANKS + cards % RANKS, cards)


def card_scores(net: QNetwork, cards: torch.Tensor, called: torch.Tensor) -> torch.Tensor:
    """Return the net's score of each of the hand's cards per slot."""
    out = net.forward(features(cards, called)).view(-1, SLOTS, DECK)
    return torch.gather(out, 2, cards[:, None].expand(-1, SLOTS, -1))


def pass_log_probs(scores: torch.Tensor, passes: torch.Tensor) -> torch.Tensor:
    """Return the log-probability of each of the ``passes`` [n, k, 3]."""
    n, k, _ = passes.shape
    each = scores[:, None].expand(-1, k, -1, -1).reshape(n * k, SLOTS, -1)
    taken = passes.reshape(n * k, SLOTS)
    return slot_log_probs(each, taken).gather(2, taken[:, :, None]).sum((1, 2)).view(n, k)


class Tuner:
    """The loss and the held-out value of a net against the one it started from."""

    def __init__(self, data: Played, start: QNetwork, keep: float) -> None:
        """Weigh the distance to ``start`` with ``keep`` (in POINTS per nat)."""
        self.data = data
        self.start = copy.deepcopy(start).eval()
        self.keep = keep

    def among_tried(self, net: QNetwork, idx: torch.Tensor, cards: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        """Return the log-probabilities among the tried passes and the net's scores."""
        scores = card_scores(net, cards, self.data.called[idx])
        logp = pass_log_probs(scores, self.data.passes[idx]).masked_fill(~self.data.tried[idx], IMPOSSIBLE)
        return torch.log_softmax(logp, 1), scores

    def loss(self, net: QNetwork, idx: torch.Tensor) -> torch.Tensor:
        """Minus the expected points among the tried passes, plus ``keep`` times KL(start || net)."""
        cards = permute_suits(self.data.cards[idx])
        logp, scores = self.among_tried(net, idx, cards)
        tried = self.data.tried[idx]
        points = self.data.points[idx]
        gain = (points - points.sum(1, keepdim=True) / tried.sum(1, keepdim=True)) * tried
        with torch.no_grad():
            before = card_scores(self.start, cards, self.data.called[idx])
            taken = picks(before)
            old = slot_log_probs(before, taken)
        moved = (old.exp() * (old - slot_log_probs(scores, taken))).sum((1, 2))
        return (self.keep * moved - (logp.exp() * gain).sum(1)).mean()

    def gain(self, net: QNetwork, idx: torch.Tensor) -> tuple[float, float, float]:
        """Return the points gained over the starting net by the likeliest tried pass, its error, how often it moves."""
        gains, moves = [], []
        for part in idx.split(8192):
            cards = self.data.cards[part]
            new = self.among_tried(net, part, cards)[0].argmax(1)
            old = self.among_tried(self.start, part, cards)[0].argmax(1)
            rows = torch.arange(part.numel(), device=part.device)
            gains.append((self.data.points[part][rows, new] - self.data.points[part][rows, old]) * POINTS)
            moves.append((new != old).float())
        gained = torch.cat(gains)
        return float(gained.mean()), float(gained.std() / gained.numel() ** 0.5), float(torch.cat(moves).mean())


def main() -> None:
    """Parse the arguments, tune and export the net."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--init", type=Path, required=True)
    p.add_argument("--jsonl", default="", help="passes played out")
    p.add_argument("--values", default="", help="or passes the value net valued (schupf_value.py)")
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--keep", type=float, default=0.1, help="price of moving away from --init (100 points per nat)")
    p.add_argument("--epochs", type=int, default=8)
    p.add_argument("--batch", type=int, default=1024)
    p.add_argument("--lr", type=float, default=3e-4)
    p.add_argument("--val-fraction", type=float, default=0.15)
    args = p.parse_args()
    device = select_device()
    torch.manual_seed(1)
    played = load_values(args.values) if args.values else load_played(args.jsonl)
    data = Played(*(t.to(device) for t in (played.cards, played.called, played.passes, played.points, played.tried)))
    net = load_mlp(args.init).to(device)
    tuner = Tuner(data, net, args.keep)
    n = data.cards.shape[0]
    # Whole rounds are held out: the rows are in the order of play.
    split = n - int(n * args.val_fraction)
    held_out = torch.arange(split, n, device=device)
    print(f"{n} decisions, {n - split} held out, keep {args.keep}", flush=True)

    def evaluate(tuned: QNetwork, epoch: int) -> float:
        gain, error, moves = tuner.gain(tuned, held_out)
        print(
            f"epoch {epoch + 1}: held out {gain:+.2f} ± {error:.2f} points per schupf, changes {moves:.1%}", flush=True
        )
        return -gain

    best = -fit(
        net,
        torch.arange(split, device=device),
        Schedule(args.epochs, args.batch, args.lr, ema=0.99),
        Objective(lambda idx: tuner.loss(net, idx), evaluate),
    )
    export_safetensors(net, args.output, metadata={"kind": "schupf_net"})
    print(f"saved {args.output}: {best:+.2f} points per schupf held out")


if __name__ == "__main__":
    main()
