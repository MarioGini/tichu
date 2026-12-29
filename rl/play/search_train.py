#!/usr/bin/env python3
"""Teach the play net the search's values (rows of ``build/bin/search_labels``).

  rl/.venv/bin/python -m rl.play.search_train --data='rl/outputs/search1/rows/*.bin' \
      --init=rl/outputs/search1/start.safetensors --output=rl/outputs/search1/taught.safetensors

The policy pi (softmax of the net's points / ``--temperature``, as in PPO) maximises its expected worth over the
moves played out, minus ``--stay`` points per nat of KL from the net that made the rows. The loss is linear in the
labels, so their noise averages out instead of being fitted as a "best move" would be.

Matches held out (``--val``) score every epoch: what the net's own best move is worth over the starting net's, in
points per decision; the best epoch is written. ``ceiling``: the same for picking by one half of the deals and
scoring by the other.
"""

from __future__ import annotations

import argparse
import copy
from dataclasses import dataclass
from pathlib import Path
from typing import NamedTuple, cast, override

import torch

from rl.common.qnet import QNetwork, gather_batch_indices, load_qnetwork_from_safetensors, select_device
from rl.play.rollout_train import export_play_net
from rl.play.search_data import SearchRows, load
from rl.ppo.ppo_train import SCALE, log_softmax
from rl.ppo.widen import widen

EVAL_BATCH = 8192
UNPLAYED = -1e9  # below any worth or score


@dataclass(frozen=True)
class Batch:
    """The options of some decisions."""

    x: torch.Tensor  # (rows, inputs)
    group: torch.Tensor  # (rows,) the decision
    worth: torch.Tensor  # (rows, 2), NaN: not played out
    k: int  # decisions


def batch_of(rows: SearchRows, idx: torch.Tensor) -> Batch:
    """Return the options of decisions ``idx``."""
    act, group, _ = gather_batch_indices(idx, rows.starts)
    return Batch(torch.cat([rows.s[idx].float()[group], rows.a[act].float()], 1), group, rows.worth[act], idx.numel())


def scores(net: QNetwork, batch: Batch) -> torch.Tensor:
    """Return the net's points of every option."""
    return cast("torch.Tensor", net(batch.x)).squeeze(-1) * SCALE


def best_worth(score: torch.Tensor, worth: torch.Tensor, group: torch.Tensor, k: int) -> torch.Tensor:
    """Return per decision the ``worth`` of the played-out option with the highest ``score`` (ties: their mean)."""
    played = ~worth.isnan()
    score = torch.where(played, score, UNPLAYED)
    top = torch.full((k,), UNPLAYED, dtype=score.dtype, device=score.device).scatter_reduce(0, group, score, "amax")
    best = (played & (score >= top[group])).to(worth.dtype)
    total = torch.zeros(k, dtype=worth.dtype, device=worth.device).scatter_add(0, group, best * worth.nan_to_num())
    return total / torch.zeros_like(total).scatter_add(0, group, best).clamp_min(1)


class Gain(NamedTuple):
    """Points per decision and their standard error."""

    mean: float
    se: float

    @override
    def __str__(self) -> str:
        """Return ``+1.23 ± 0.04``."""
        return f"{self.mean:+.2f} ± {self.se:.2f}"


def gain_of(x: torch.Tensor) -> Gain:
    """Return the mean of the decisions' gains ``x``."""
    return Gain(float(x.mean()), float(x.std() / x.numel() ** 0.5))


def gain(net: QNetwork, rows: SearchRows, idx: torch.Tensor) -> Gain:
    """Return what the net's best moves are worth over the starting net's, and the standard error."""
    out = []
    net.eval()
    with torch.no_grad():
        for part in idx.split(EVAL_BATCH):
            batch = batch_of(rows, part)
            out.append(best_worth(scores(net, batch), batch.worth.mean(1), batch.group, batch.k))
    return gain_of(torch.cat(out))


def ceiling(rows: SearchRows, idx: torch.Tensor) -> Gain:
    """Return the gain of picking by one half of the deals, scored by the other."""
    act, group, _ = gather_batch_indices(idx, rows.starts)
    worth = rows.worth[act]
    k = idx.numel()
    halves = [best_worth(worth[:, h], worth[:, 1 - h], group, k) for h in (0, 1)]
    return gain_of((halves[0] + halves[1]) / 2)


def loss_of(net: QNetwork, start: QNetwork, batch: Batch, temperature: float, stay: float) -> torch.Tensor:
    """Return minus the policy's expected worth plus ``stay`` times its KL from the starting policy, in points."""
    with torch.no_grad():
        before = log_softmax(scores(start, batch) / temperature, batch.group, batch.k)
        worth = batch.worth.mean(1)
        played = ~worth.isnan()
        # Moves not played out count as average: no push either way.
        share = before.exp() * played
        total = torch.zeros(batch.k, device=worth.device).scatter_add(0, batch.group, share).clamp_min(1e-9)
        mean = torch.zeros_like(total).scatter_add(0, batch.group, share * worth.nan_to_num()) / total
        edge = torch.where(played, worth.nan_to_num() - mean[batch.group], 0.0)
    logp = log_softmax(scores(net, batch) / temperature, batch.group, batch.k)
    return (logp.exp() * (stay * (logp - before) - edge)).sum() / batch.k


def split(rows: SearchRows, share: float) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the decisions to learn from and those of the ``share`` of the matches held out (always the same)."""
    matches = int(rows.match.max()) + 1
    held = torch.zeros(matches, dtype=torch.bool)
    held[torch.randperm(matches, generator=torch.Generator().manual_seed(1))[: round(share * matches)]] = True
    mask = held[rows.match]
    return torch.nonzero(~mask).squeeze(1), torch.nonzero(mask).squeeze(1)


class Teacher:
    """The net that learns, its optimizer and the running average that is scored and kept."""

    def __init__(self, net: QNetwork, start: QNetwork, steps: int, args: argparse.Namespace) -> None:
        """Set up ``steps`` steps from ``net``, held near ``start``."""
        self.net, self.start, self.args = net, start, args
        self.opt = torch.optim.AdamW(net.parameters(), lr=args.lr, weight_decay=args.weight_decay)
        self.schedule = torch.optim.lr_scheduler.OneCycleLR(
            self.opt, args.lr, total_steps=max(1, steps), pct_start=0.05
        )
        ema = torch.optim.swa_utils.get_ema_multi_avg_fn(0.999)
        self.average = torch.optim.swa_utils.AveragedModel(net, multi_avg_fn=ema)

    def epoch(self, rows: SearchRows, learn: torch.Tensor) -> float:
        """Run one pass over ``learn``; return the mean loss."""
        self.net.train()
        size = self.args.batch
        order = learn[torch.randperm(learn.numel())]
        losses = []
        for i in range(0, order.numel() - size + 1, size):
            batch = batch_of(rows, order[i : i + size])
            loss = loss_of(self.net, self.start, batch, self.args.temperature, self.args.stay)
            self.opt.zero_grad(set_to_none=True)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(self.net.parameters(), 1.0)
            self.opt.step()
            self.schedule.step()
            self.average.update_parameters(self.net)
            losses.append(float(loss.detach()))
        return sum(losses) / max(1, len(losses))


def train(args: argparse.Namespace) -> None:
    """Train and write the best epoch."""
    device = select_device()
    torch.manual_seed(args.seed)
    rows = load(sorted(Path().glob(args.data)))
    learn, val = split(rows, args.val)
    print(f"{learn.numel()} decisions, {val.numel()} held out; ceiling {ceiling(rows, val)}", flush=True)
    net = load_qnetwork_from_safetensors(Path(args.init), device)
    if args.hidden:
        net = widen(net, [int(h) for h in args.hidden.split(",")]).to(device)
    start = load_qnetwork_from_safetensors(Path(args.start or args.init), device).eval()
    teacher = Teacher(net, start, args.epochs * (learn.numel() // args.batch), args)
    best, best_net = gain(net, rows, val), copy.deepcopy(net)
    print(f"epoch 0: held out {best}", flush=True)
    for epoch in range(1, args.epochs + 1):
        loss = teacher.epoch(rows, learn)
        averaged = cast("QNetwork", teacher.average.module)
        now = gain(averaged, rows, val)
        seen = gain(averaged, rows, learn[: val.numel()])
        print(f"epoch {epoch}: loss {loss:.3f}, held out {now}, seen {seen}", flush=True)
        if now.mean > best.mean:
            best, best_net = now, copy.deepcopy(averaged)
    export_play_net(best_net, Path(args.output), 0)
    print(f"wrote {args.output}: held out {best}")


def main() -> None:
    """Train from the command line."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True, help="glob of rows files (from the working directory)")
    p.add_argument("--init", required=True, help="play net to go on from")
    p.add_argument("--start", default="", help="the net that made the rows (default: --init)")
    p.add_argument("--output", required=True)
    p.add_argument("--hidden", default="", help="widen the net to these hidden layers first")
    p.add_argument("--temperature", type=float, default=5.0, help="points per logit of the policy")
    p.add_argument("--stay", type=float, default=5.0, help="points per nat of KL from the starting policy")
    p.add_argument("--epochs", type=int, default=6)
    p.add_argument("--batch", type=int, default=1024, help="decisions per step")
    p.add_argument("--lr", type=float, default=5e-4)
    p.add_argument("--weight-decay", type=float, default=1e-4)
    p.add_argument("--val", type=float, default=0.1, help="share of the matches held out")
    p.add_argument("--seed", type=int, default=1)
    train(p.parse_args())


if __name__ == "__main__":
    main()
