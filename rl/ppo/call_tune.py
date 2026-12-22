#!/usr/bin/env python3
r"""Improve a call actor on what calling was worth, played out by our bot.

``headless --counterfactual-calls`` plays each call decision's round out twice on
the same deal, with the call and without it. The tuned actor calls where that
gained points and pays for moving away from the starting actor where the results
do not justify it. Decisions a partner's Grand Tichu forbids are left out.

  rl/.venv/bin/python -m rl.ppo.call_tune --kind=tichu --init=ACTOR \
      --jsonl='rl/outputs/calls2/*.jsonl' --output=rl/outputs/calls2/tichu.safetensors
"""

from __future__ import annotations

import argparse
import copy
import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch
from torch.nn import functional

from rl.common.qnet import select_device
from rl.common.training import Objective, Schedule, expand, fit
from rl.ppo.call_actor import CallActor, load_call_actor, save_call_actor

POINTS = 100.0


def received_onehot(received: list[int]) -> list[float]:
    """One-hot the received schupf cards from left, partner and right (-1 = none yet)."""
    out = [0.0] * (3 * 56)
    for block, slot in enumerate(received):
        if slot >= 0:
            out[block * 56 + slot] = 1.0
    return out


@dataclass(frozen=True)
class CallRows:
    """Call features, the heuristic's margin and the points the call gained (in POINTS)."""

    x: torch.Tensor
    margin: torch.Tensor
    gained: torch.Tensor


def load_call_rows(pattern: str, kind: str) -> CallRows:
    """Read the played-out ``kind`` decisions of the files matching ``pattern``."""
    x, margin, gained = [], [], []
    for path in expand(pattern):
        with path.open(encoding="utf-8") as fh:
            for line in fh:
                if f'"call":"{kind}"' not in line or '"cf":' not in line or '"margin":' not in line:
                    continue
                row = json.loads(line)
                x.append(np.asarray(row["state_features"] + received_onehot(row["received"]), np.float16))
                margin.append(row["margin"])
                gained.append(row["cf"] / POINTS)
    if not x:
        msg = f"no played-out {kind} decisions in {pattern}"
        raise SystemExit(msg)
    return CallRows(torch.from_numpy(np.stack(x)), torch.tensor(margin), torch.tensor(gained))


class CallTuner:
    """The loss and the held-out value of an actor against the one it started from."""

    def __init__(self, data: CallRows, start: CallActor, keep: float) -> None:
        """Weigh the distance to ``start`` with ``keep`` (in POINTS per nat)."""
        self.data = data
        self.start = copy.deepcopy(start).eval()
        self.keep = keep

    def logits(self, actor: CallActor, idx: torch.Tensor) -> torch.Tensor:
        """Return the actor's logits of calling."""
        return actor.forward(self.data.x[idx].float(), self.data.margin[idx])

    def loss(self, actor: CallActor, idx: torch.Tensor) -> torch.Tensor:
        """Minus the expected points gained by calling, plus ``keep`` times KL(start || actor)."""
        logit = self.logits(actor, idx)
        with torch.no_grad():
            before = self.logits(self.start, idx)
            p = torch.sigmoid(before)
            entropy = functional.binary_cross_entropy_with_logits(before, p)
        moved = functional.binary_cross_entropy_with_logits(logit, p) - entropy
        return self.keep * moved - (torch.sigmoid(logit) * self.data.gained[idx]).mean()

    def gain(self, actor: CallActor, idx: torch.Tensor) -> tuple[float, float, float, float]:
        """Return points gained per decision over the start, the error, and the call rates before and after."""
        new = torch.cat([self.logits(actor, part) > 0 for part in idx.split(8192)]).float()
        old = torch.cat([self.logits(self.start, part) > 0 for part in idx.split(8192)]).float()
        gained = (new - old) * self.data.gained[idx] * POINTS
        return float(gained.mean()), float(gained.std() / gained.numel() ** 0.5), float(old.mean()), float(new.mean())


def main() -> None:
    """Parse the arguments, tune and write the actor."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--kind", choices=["tichu", "grand"], required=True)
    p.add_argument("--init", type=Path, required=True)
    p.add_argument("--jsonl", required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--keep", type=float, default=0.1, help="price of moving away from --init (100 points per nat)")
    p.add_argument("--epochs", type=int, default=6)
    p.add_argument("--batch", type=int, default=2048)
    p.add_argument("--lr", type=float, default=3e-4)
    p.add_argument("--val-fraction", type=float, default=0.15)
    args = p.parse_args()
    device = select_device()
    torch.manual_seed(1)
    rows = load_call_rows(args.jsonl, args.kind)
    data = CallRows(rows.x.to(device), rows.margin.to(device), rows.gained.to(device))
    actor = load_call_actor(args.init).to(device)
    tuner = CallTuner(data, actor, args.keep)
    n = data.x.shape[0]
    # Whole rounds are held out: the rows are in the order of play.
    split = n - int(n * args.val_fraction)
    held_out = torch.arange(split, n, device=device)
    print(f"{args.kind}: {n} decisions, {n - split} held out, keep {args.keep}", flush=True)

    def evaluate(tuned: CallActor, epoch: int) -> float:
        gain, error, before, after = tuner.gain(tuned, held_out)
        print(
            f"epoch {epoch + 1}: held out {gain:+.3f} ± {error:.3f} points per decision, "
            f"calls {before:.1%} -> {after:.1%}",
            flush=True,
        )
        return -gain

    best = -fit(
        actor,
        torch.arange(split, device=device),
        Schedule(args.epochs, args.batch, args.lr, ema=0.99),
        Objective(lambda idx: tuner.loss(actor, idx), evaluate),
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    save_call_actor(actor, args.output)
    print(f"saved {args.output}: {best:+.3f} points per decision held out")


if __name__ == "__main__":
    main()
