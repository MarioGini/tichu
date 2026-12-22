#!/usr/bin/env python3
r"""Teach the play net what the shipped bot's search finds (expert iteration for the small play net).

The bot searches its own games (``headless --ai=v12 --play-rows``); every searched decision gives the mean value
of each candidate over the sampled worlds. The net moves its probability towards the candidates the search
valued more (the expected search value of its softmax policy), and pays a KL penalty for leaving the starting
net where the values do not justify it. Generate with ``even=1``: every candidate sees the same worlds, so the
noise is independent of the net's choice. Halving's own means are too low for all moves but the net's.

  build/bin/headless --ai=v12:budget=56,cw=0,even=1 --episodes=25 --format=none --play-rows=rows/1.jsonl
  rl/.venv/bin/python -m rl.play.search_train --pack='rows/*.jsonl'      # to npz, a tenth of the size
  rl/.venv/bin/python -m rl.play.search_train --data='rows/*.npz' \
      --init=assets/bots/tichu_q_ppo2.safetensors --output=play.safetensors
"""

from __future__ import annotations

import argparse
import copy
import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch

from rl.common.qnet import QNetwork, load_qnetwork_from_safetensors, select_device
from rl.common.training import Objective, Schedule, expand, fit
from rl.play.rollout_train import export_play_net, permute_suits

POINTS = 100.0
CHUNK = 4096


@dataclass(frozen=True)
class Searched:
    """Decisions with their candidates back to back: ``starts[i]:starts[i + 1]`` are decision i's rows of a, q, n."""

    s: torch.Tensor  # [d, state]
    starts: torch.Tensor  # [d + 1]
    a: torch.Tensor  # [m, action]
    q: torch.Tensor  # [m], points; NaN = not evaluated
    n: torch.Tensor  # [m], worlds
    file: torch.Tensor  # [d]


def pack(path: Path) -> None:
    """Replace a ``--play-rows`` file by an npz with the columns this training reads."""
    s, counts, a, q, n = [], [], [], [], []
    with path.open(encoding="utf-8") as fh:
        for line in fh:
            row = json.loads(line)
            s.append(np.asarray(row["s"], np.float16))
            counts.append(len(row["q"]))
            a.append(np.asarray(row["f"], np.float16))
            q += [np.nan if x is None else x for x in row["q"]]
            n += row["n"]
    tmp = path.with_suffix(".tmp.npz")
    np.savez_compressed(
        tmp,
        s=np.stack(s),
        starts=np.concatenate([[0], np.cumsum(counts)]).astype(np.int64),
        a=np.concatenate(a),
        q=np.asarray(q, np.float32),
        n=np.asarray(n, np.int16),
    )
    tmp.replace(path.with_suffix(".npz"))
    path.unlink()


def load(files: list[Path]) -> Searched:
    """Concatenate packed files."""
    cols: dict[str, list[np.ndarray]] = {k: [] for k in ("s", "starts", "a", "q", "n", "file")}
    actions = 0
    for i, path in enumerate(files):
        with np.load(path) as d:
            starts = d["starts"]
            cols["starts"].append((starts if i == len(files) - 1 else starts[:-1]) + actions)
            cols["file"].append(np.full(len(starts) - 1, i))
            actions += int(starts[-1])
            for k in "saqn":
                cols[k].append(d[k])
    t = {k: torch.from_numpy(np.concatenate(v)) for k, v in cols.items()}
    return Searched(t["s"], t["starts"], t["a"], t["q"], t["n"], t["file"])


@dataclass(frozen=True)
class Batch:
    """The candidates of some decisions padded to one width: ``there`` marks real ones."""

    x: torch.Tensor  # [rows, state + action]
    there: torch.Tensor  # [b, w]
    q: torch.Tensor  # [b, w], NaN = not evaluated or padding


def batch(data: Searched, idx: torch.Tensor, *, permute: bool) -> Batch:
    """Gather decisions ``idx``."""
    first = data.starts[idx]
    counts = data.starts[idx + 1] - first
    width = int(counts.max())
    there = torch.arange(width) < counts[:, None]
    rows = (first[:, None] + torch.arange(width))[there]
    s = data.s[idx].float()
    if permute:
        s = permute_suits(s)
    x = torch.cat([s.repeat_interleave(counts, 0), data.a[rows].float()], 1)
    q = torch.full(there.shape, torch.nan)
    q[there] = data.q[rows]
    return Batch(x, there, q)


def scores(net: QNetwork, b: Batch) -> torch.Tensor:
    """Return the net's scores [b, w] in POINTS (-inf for padding)."""
    out = torch.full(b.there.shape, -torch.inf)
    return out.masked_scatter(b.there, net(b.x).reshape(-1))


class Learner:
    """The loss against the starting net, and the held-out gain."""

    def __init__(self, data: Searched, start: QNetwork, temperature: float, keep: float) -> None:
        """Freeze ``start``; ``temperature`` in points; ``keep`` weighs the KL to it."""
        self.data, self.start, self.temperature, self.keep = data, start.eval(), temperature / POINTS, keep

    def loss(self, net: QNetwork, idx: torch.Tensor) -> torch.Tensor:
        """Minus the expected search value (POINTS) of the softmax policy, plus keep * KL(new || start)."""
        b = batch(self.data, idx, permute=True)
        now = scores(net, b) / self.temperature
        with torch.no_grad():
            before = torch.log_softmax(scores(self.start, b) / self.temperature, 1)
        logp = torch.log_softmax(now, 1).masked_fill(~b.there, 0)
        kl = (logp.exp() * (logp - before.masked_fill(~b.there, 0)) * b.there).sum(1)
        # Among the evaluated candidates; the mean is a baseline without effect on the gradient's expectation.
        seen = ~b.q.isnan()
        among = torch.softmax(now.masked_fill(~seen, -torch.inf), 1)
        q = b.q.nan_to_num(0) / POINTS
        base = (q * seen).sum(1, keepdim=True) / seen.sum(1, keepdim=True)
        value = (among * (q - base) * seen).sum(1)
        return (self.keep * kl - value).mean()

    @torch.no_grad()
    def gain(self, net: QNetwork, idx: torch.Tensor) -> tuple[float, float, float]:
        """Search value of the net's choice minus the starting net's (points per decision, its error), and changes."""
        diffs, changed = [], []
        for part in idx.split(CHUNK):
            b = batch(self.data, part, permute=False)
            seen = ~b.q.isnan()
            new, old = (scores(m, b).masked_fill(~seen, -torch.inf).argmax(1, keepdim=True) for m in (net, self.start))
            diffs.append((b.q.gather(1, new) - b.q.gather(1, old)).squeeze(1))
            changed.append(new != old)
        d = torch.cat(diffs)
        return float(d.mean()), float(d.std() / len(d) ** 0.5), float(torch.cat(changed).float().mean())


def main() -> None:
    """Pack rows, or train and export a play net."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a = p.add_argument
    a("--pack", default="", help="turn these --play-rows files into npz files, then stop")
    a("--data", default="")
    a("--init", default="assets/bots/tichu_q_ppo2.safetensors")
    a("--start", default="", help="net the gain and the KL are measured from (default: --init)")
    a("--output", default="")
    a("--temperature", type=float, default=5.0, help="points; the one PPO played with")
    a("--keep", type=float, default=0.05)
    a("--epochs", type=int, default=4)
    a("--batch", type=int, default=1024)
    a("--lr", type=float, default=3e-4)
    a("--val-files", type=int, default=2)
    args = p.parse_args()
    if args.pack:
        for path in expand(args.pack):
            pack(path)
        return
    torch.manual_seed(0)
    data = load(expand(args.data))
    device = select_device()
    net = load_qnetwork_from_safetensors(Path(args.init), device)
    learner = Learner(
        data, load_qnetwork_from_safetensors(Path(args.start or args.init), device), args.temperature, args.keep
    )
    held = data.file < args.val_files
    val, train = (torch.nonzero(m).squeeze(1) for m in (held, ~held))
    print(f"{len(train)} decisions, {len(val)} held out", flush=True)

    def evaluate(now: QNetwork, epoch: int) -> float:
        gain, error, changed = learner.gain(now, val)
        print(
            f"epoch {epoch + 1}: {gain:+.2f} ± {error:.2f} points per decision held out, {100 * changed:.1f}% changed",
            flush=True,
        )
        return -gain

    schedule = Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr, clip=1.0, ema=0.998)
    out = Path(args.output)
    fit(
        net,
        train,
        schedule,
        Objective(
            lambda i: learner.loss(net, i),
            evaluate,
            lambda best: export_play_net(copy.deepcopy(best), out, len(train)),
            best=0.0,
        ),
    )


if __name__ == "__main__":
    main()
