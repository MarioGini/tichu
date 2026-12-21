r"""Label random hands with a TichuBot model's schupf, to train our schupf net on.

``rl/schupf_calls/schupf_net_train.py`` reads the file. No games are played: the
model sees only the 14 cards and who called, so hands are dealt and calls drawn
at random. Run like the bridge (``tichubot_bridge.py``), with the TichuBot
checkout as the working directory and its own Python:

  cd build/external/TichuBot
  .venv/bin/python ../../../tool/external/tichubot_schupf_labels.py --hands=250000 --seed=1 --output=labels/1.npz

Arrays, one row per hand (cards are the app's numbers, suits in its order):
``cards`` [n, 14], ``called`` [n, 4] (Grand Tichu by me, left, partner, right)
and ``logits`` [n, 3, 14] (the model's score of passing each of the cards to
left, partner and right).
"""

from __future__ import annotations

import argparse
import importlib
from pathlib import Path
from typing import TYPE_CHECKING, cast

import numpy as np
import torch

if TYPE_CHECKING:
    from collections.abc import Callable

SEATS = 4
HAND = 14
DECK = 56
OWN_CALL_RATE = 0.3
OTHER_CALL_RATE = 0.2
SLOTS = 3
BATCH = 4096
# TichuBot's card order (Ma, Hu, Ph, Dr, then the suits) as the app numbers it.
APP_CARD = np.concatenate([np.arange(52, DECK), np.arange(52)]).astype(np.uint8)


class Teacher:
    """A TichuBot model's schupf head."""

    def __init__(self, model_name: str) -> None:
        """Load ``checkpoints/<model_name>_schupf.pt``."""
        checkpoint = f"checkpoints/{model_name}_schupf.pt"
        if not Path(checkpoint).exists():
            msg = f"no {checkpoint}: run in the TichuBot checkout (tool/external/setup.sh)"
            raise SystemExit(msg)
        load = cast("Callable[..., torch.nn.Module]", importlib.import_module("tichubot.checkpoints").load_head)
        self.model = load(importlib.import_module("tichubot.rl.models.schupfen").Schupfer, checkpoint).eval()
        self.table = cast("Callable[..., object]", importlib.import_module("tichubot.data.preprocess").pre_round_tichu)
        self.encode = cast(
            "Callable[[str, object, int], np.ndarray]", importlib.import_module("tichubot.env.env").head_input
        )
        self.names = cast("list[str]", importlib.import_module("tichubot.game.cards").CARD_ORDER)

    def inputs(self, deal: np.ndarray, seat: int, called: np.ndarray) -> np.ndarray:
        """Return what the head reads for ``seat``; ``called`` counts from that seat."""
        hands = [[self.names[c] for c in hand] for hand in deal]
        return self.encode("schupf", self.table(hands, np.roll(called, seat).astype(int), [0] * SEATS), seat)

    def scores(self, inputs: list[np.ndarray], cards: np.ndarray) -> np.ndarray:
        """Return the head's score of each of the hands' ``cards`` for left, partner and right."""
        held = torch.from_numpy(cards.astype(np.int64))[:, None].expand(-1, SLOTS, -1)
        with torch.no_grad():
            out = cast("torch.Tensor", self.model(torch.from_numpy(np.stack(inputs))))
        return out.float().view(-1, SLOTS, DECK).gather(2, held).numpy().astype(np.float32)


def label(teacher: Teacher, hands: int, rng: np.random.Generator) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Deal ``hands`` hands; return their cards, the calls and the teacher's scores."""
    cards = np.concatenate([np.sort(rng.permutation(DECK).reshape(SEATS, HAND), 1) for _ in range(hands // SEATS)])
    rates = np.where(np.arange(SEATS) == 0, OWN_CALL_RATE, OTHER_CALL_RATE)
    called = rng.random((len(cards), SEATS)) < rates
    logits = []
    for start in range(0, len(cards), BATCH):
        inputs = [
            teacher.inputs(cards[i - i % SEATS :][:SEATS], i % SEATS, called[i])
            for i in range(start, min(start + BATCH, len(cards)))
        ]
        logits.append(teacher.scores(inputs, cards[start : start + BATCH]))
    return APP_CARD[cards], called.astype(np.uint8), np.concatenate(logits)


def main() -> None:
    """Parse the arguments and write the labels."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--model", default="ppo_r4_2800")
    p.add_argument("--hands", type=int, default=250_000)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    torch.set_num_threads(1)
    cards, called, logits = label(Teacher(args.model), args.hands, np.random.default_rng(args.seed))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    np.savez(args.output, cards=cards, called=called, logits=logits)
    print(f"{len(cards)} hands -> {args.output}")


if __name__ == "__main__":
    main()
