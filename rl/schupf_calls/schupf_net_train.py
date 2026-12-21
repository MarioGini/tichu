#!/usr/bin/env python3
r"""Train the schupf net: a policy that may pass any card of the hand to anyone.

The net scores every card for left, partner and right (Dart ``SchupfNet``); the
cards are taken in that order, each only once. It keeps to no rule: not to odd
cards for the left and even ones for the right opponent, not to a high card for
the partner. It learns another bot's schupf from labelled random hands
(``tool/external/tichubot_schupf_labels.py``), by cross-entropy on that bot's own
probabilities.

  rl/.venv/bin/python -m rl.schupf_calls.schupf_net_train \
      --labels=rl/outputs/schupf_net/labels --output=rl/outputs/schupf_net/schupf_net.safetensors
"""

from __future__ import annotations

import argparse
import time
from dataclasses import dataclass
from pathlib import Path
from typing import cast

import numpy as np
import torch
from torch.nn import functional

from rl.common.qnet import QNetwork, export_safetensors, select_device
from rl.common.training import Objective, Schedule, fit

DECK = 56
RANKS = 13
SUITS = 4
SLOTS = 3
CALLS = 4  # called (Grand) Tichu: me, left, partner, right
COUNTS = SUITS - 1  # per rank: at least two, three, four of it
INPUTS = DECK + CALLS + COUNTS * RANKS
EVAL_BATCH = 65536
TAKEN = -1e9


@dataclass(frozen=True)
class Labels:
    """Hands (14 card numbers), who called, and the taught bot's scores of the cards per slot."""

    cards: torch.Tensor
    called: torch.Tensor
    logits: torch.Tensor


def load_labels(folder: Path, device: torch.device) -> Labels:
    """Join every ``*.npz`` of ``folder``."""
    files = [np.load(f) for f in sorted(folder.glob("*.npz"))]
    if not files:
        msg = f"no *.npz in {folder}"
        raise SystemExit(msg)

    def joined(key: str) -> torch.Tensor:
        return torch.from_numpy(np.concatenate([cast("np.ndarray", f[key]) for f in files])).to(device)

    return Labels(joined("cards").long(), joined("called").float(), joined("logits").float())


def features(cards: torch.Tensor, called: torch.Tensor) -> torch.Tensor:
    """Return the net's inputs (Dart ``SchupfNet.features``)."""
    hand = torch.zeros(cards.shape[0], DECK, device=cards.device).scatter_(1, cards, 1.0)
    count = hand[:, : SUITS * RANKS].view(-1, SUITS, RANKS).sum(1)
    return torch.cat([hand, called] + [(count > k).float() for k in range(1, SUITS)], 1)


def picks(logits: torch.Tensor) -> torch.Tensor:
    """Choose the cards (positions in the hand) for left, partner and right, each card once."""
    logits = logits.clone()
    chosen = []
    for slot in range(SLOTS):
        best = logits[:, slot].argmax(1)
        chosen.append(best)
        logits.scatter_(2, best[:, None, None].expand(-1, SLOTS, 1), TAKEN)
    return torch.stack(chosen, 1)


def slot_log_probs(logits: torch.Tensor, taken: torch.Tensor) -> torch.Tensor:
    """Return each slot's log-probabilities of the hand's cards, those ``taken`` by earlier slots masked."""
    out = []
    masked = logits
    for slot in range(SLOTS):
        out.append(functional.log_softmax(masked[:, slot], 1))
        masked = masked.scatter(2, taken[:, slot, None, None].expand(-1, SLOTS, 1), TAKEN)
    return torch.stack(out, 1)


class Trainer:
    """The labels and the losses on them."""

    def __init__(self, data: Labels, held_out: int) -> None:
        """Hold out the last ``held_out`` hands."""
        self.data = data
        self.held_out = held_out
        self.train_idx = torch.arange(data.cards.shape[0] - held_out, device=data.cards.device)
        self.started = time.time()

    def scores(self, net: QNetwork, idx: torch.Tensor) -> torch.Tensor:
        """Return the net's scores of each hand's cards per slot."""
        cards = self.data.cards[idx]
        out = net.forward(features(cards, self.data.called[idx])).view(-1, SLOTS, DECK)
        return torch.gather(out, 2, cards[:, None].expand(-1, SLOTS, -1))

    def loss(self, net: QNetwork, idx: torch.Tensor) -> torch.Tensor:
        """Cross-entropy between the taught bot's and the net's choice, slot by slot."""
        teacher = self.data.logits[idx]
        taken = picks(teacher)
        target = slot_log_probs(teacher, taken).exp()
        return -(target * slot_log_probs(self.scores(net, idx), taken)).sum(2).sum(1).mean()

    def evaluate(self, net: QNetwork, epoch: int) -> float:
        """Print the agreement on the held-out hands; return the share of schupfs that differ."""
        n = self.data.cards.shape[0]
        same = [
            picks(self.scores(net, idx)) == picks(self.data.logits[idx])
            for idx in torch.arange(n - self.held_out, n, device=self.data.cards.device).split(EVAL_BATCH)
        ]
        agree = torch.cat(same)
        left, partner, right = agree.float().mean(0).tolist()
        whole = float(agree.all(1).float().mean())
        print(
            f"epoch {epoch + 1}: same card left {left:.1%} partner {partner:.1%} right {right:.1%}, "
            f"all three {whole:.1%} ({time.time() - self.started:.0f}s)",
            flush=True,
        )
        return 1.0 - whole


def main() -> None:
    """Parse the arguments, train and export the net."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--labels", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--hidden", default="256,256")
    p.add_argument("--epochs", type=int, default=12)
    p.add_argument("--batch", type=int, default=2048)
    p.add_argument("--lr", type=float, default=3e-3)
    p.add_argument("--held-out", type=int, default=50_000)
    args = p.parse_args()
    device = select_device()
    torch.manual_seed(1)
    trainer = Trainer(load_labels(args.labels, device), args.held_out)
    net = QNetwork(INPUTS, [int(h) for h in args.hidden.split(",")], SLOTS * DECK).to(device)
    print(f"{trainer.train_idx.numel()} hands, {INPUTS} inputs, hidden {args.hidden}")

    def save(best: QNetwork) -> None:
        export_safetensors(best, args.output, metadata={"kind": "schupf_net"})

    differ = fit(
        net,
        trainer.train_idx,
        Schedule(args.epochs, args.batch, args.lr, ema=0.999),
        Objective(lambda idx: trainer.loss(net, idx), trainer.evaluate, on_best=save),
    )
    print(f"saved {args.output}: {1 - differ:.1%} of schupfs as the taught bot's")


if __name__ == "__main__":
    main()
