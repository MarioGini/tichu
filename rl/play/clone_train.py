#!/usr/bin/env python3
r"""Train a play net to choose what another bot chose (behaviour cloning), e.g. a clone of TichuBot.

Rows come from recorded games (``build/bin/clone_rows``, ``lib/headless/clone_rows_from_records.dart``):
per sampled turn the state features, every legal action's features and the recorded choice. The net
keeps the play net's shape (one score per action, :mod:`qnet`); its scores, divided by a learned
temperature, are the logits of a softmax over the turn's actions, trained by cross-entropy on the
recorded choice. The exported net plays the clone's most likely move (``--nn-policy``, ``net=``).

  xzcat tb.games.jsonl.xz | build/bin/clone_rows --ai=tichubot --rate=0.1 > rows/tb.bin
  rl/.venv/bin/python -m rl.play.clone_train --rows=rows \
      --init-from=assets/bots/tichu_q_ppo3.safetensors --output=tb_clone.safetensors
"""

from __future__ import annotations

import argparse
import json
import time
from dataclasses import dataclass
from pathlib import Path
from typing import cast

import numpy as np
import torch
from torch import nn

from rl.common.qnet import QNetwork, gather_batch_indices, load_qnetwork_from_safetensors, select_device
from rl.common.training import Objective, Schedule, fit
from rl.play.play_net import export_play_net, permute_suits
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, TOTAL_FEATURE_COUNT

HEADER_INTS = 3  # action count, chosen index, match
EVAL_CHUNK = 65536


@dataclass
class Decisions:
    """Recorded decisions (state once, float16) with their legal actions (one row each)."""

    s: torch.Tensor  # (D, ACTION_OFFSET) float16
    a: torch.Tensor  # (rows, ACTION_FEATURE_COUNT) float16
    starts: torch.Tensor  # (D + 1,) long
    chosen: torch.Tensor  # (D,) row of the recorded choice
    game: torch.Tensor  # (D,) long match id

    @property
    def num_decisions(self) -> int:
        """Number of decisions."""
        return int(self.starts.numel() - 1)


def _parse(body: memoryview, s_len: int, a_len: int) -> tuple[list[np.ndarray], list[np.ndarray], np.ndarray]:
    """Return the states, the action blocks and (action count, chosen, match) per row of a file's body."""
    states, actions, heads = [], [], []
    at = 0
    while at < len(body):
        head = np.frombuffer(body, np.int32, HEADER_INTS, at)
        at += 4 * HEADER_INTS
        x = np.frombuffer(body, np.float32, s_len + int(head[0]) * a_len, at)
        at += 4 * x.size
        states.append(x[:s_len])
        actions.append(x[s_len:].reshape(int(head[0]), a_len))
        heads.append(head)
    return states, actions, np.asarray(heads, np.int64).reshape(-1, HEADER_INTS)


def read_rows(path: Path) -> dict[str, np.ndarray]:
    """Read one ``clone_rows`` file: states, actions, decision starts, chosen rows and matches."""
    raw = path.read_bytes()
    end = raw.index(b"\n")
    head = json.loads(raw[:end])
    if (head["s"], head["a"]) != (ACTION_OFFSET, ACTION_FEATURE_COUNT):
        msg = f"{path}: rows of {head['s']}+{head['a']} features, the net reads {ACTION_OFFSET}+{ACTION_FEATURE_COUNT}"
        raise SystemExit(msg)
    states, actions, heads = _parse(memoryview(raw)[end + 1 :], head["s"], head["a"])
    if not states:
        return {}
    starts = np.zeros(len(heads) + 1, np.int64)
    np.cumsum(heads[:, 0], out=starts[1:])
    return {
        "s": np.stack(states).astype(np.float16),
        "a": np.concatenate(actions).astype(np.float16),
        "starts": starts,
        "chosen": starts[:-1] + heads[:, 1],
        "game": heads[:, 2],
    }


def load_rows(paths: list[Path]) -> Decisions:
    """Load and join row files (each file's matches are its own)."""
    parts = [d for d in (read_rows(p) for p in paths) if d]
    rows = games = 0
    starts, chosen, game = [np.zeros(1, np.int64)], [], []
    for d in parts:
        starts.append(d["starts"][1:] + rows)
        chosen.append(d["chosen"] + rows)
        g = np.unique(d["game"], return_inverse=True)[1].astype(np.int64)
        game.append(g + games)
        games += int(g.max()) + 1
        rows += int(d["starts"][-1])
    s = torch.from_numpy(np.concatenate([d["s"] for d in parts]))
    a = torch.from_numpy(np.concatenate([d["a"] for d in parts]))
    return Decisions(
        s=s,
        a=a,
        starts=torch.from_numpy(np.concatenate(starts)),
        chosen=torch.from_numpy(np.concatenate(chosen)),
        game=torch.from_numpy(np.concatenate(game)),
    )


def split_by_match(data: Decisions, val_fraction: float, seed: int) -> tuple[torch.Tensor, torch.Tensor]:
    """Return (held-out, shuffled train) decisions, whole matches on either side."""
    rng = np.random.default_rng(seed)
    val_games = torch.from_numpy(rng.random(int(data.game.max()) + 1) < val_fraction)
    is_val = val_games[data.game]
    if not bool(is_val.any()):
        is_val[0] = True
    val = torch.nonzero(is_val).squeeze(1)
    tr = torch.nonzero(~is_val).squeeze(1)
    return val, tr[torch.from_numpy(rng.permutation(tr.numel()))]


class Clone(nn.Module):
    """A play net with a learned softmax temperature (not exported)."""

    def __init__(self, net: QNetwork) -> None:
        """Wrap ``net``."""
        super().__init__()
        self.net = net
        self.log_scale = nn.Parameter(torch.zeros(()))

    def logits(self, data: Decisions, idx: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
        """Return each row's logit, its decision in the batch and the batch decisions' first rows."""
        rows, group, offset = gather_batch_indices(idx, data.starts)
        st = permute_suits(data.s[idx].float()) if self.training else data.s[idx].float()
        out = torch.cat(
            [
                cast(
                    "torch.Tensor",
                    self.net(torch.cat([st[group[i : i + EVAL_CHUNK]], data.a[rows[i : i + EVAL_CHUNK]].float()], 1)),
                )
                for i in range(0, rows.numel(), EVAL_CHUNK)
            ]
        ).squeeze(-1)
        return out * self.log_scale.exp(), group, offset

    def nll(self, data: Decisions, idx: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        """Return each decision's negative log-likelihood of the recorded choice and whether it is the argmax."""
        z, group, offset = self.logits(data, idx)
        k = int(idx.numel())
        top = torch.full((k,), float("-inf")).scatter_reduce(0, group, z, reduce="amax")
        lse = torch.zeros(k).scatter_add_(0, group, (z - top[group]).exp()).log() + top
        pick = offset + data.chosen[idx] - data.starts[idx]
        return lse - z[pick], z[pick] >= top - 1e-9


def main() -> None:
    """Train the clone."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--rows", required=True, help="directory of clone_rows files (*.bin)")
    p.add_argument("--init-from", default="", help="start from this play net")
    p.add_argument("--hidden", default="", help="train a fresh net of this size instead")
    p.add_argument("--output", required=True)
    p.add_argument("--epochs", type=int, default=4)
    p.add_argument("--lr", type=float, default=3e-4)
    p.add_argument("--weight-decay", type=float, default=1e-4)
    p.add_argument("--batch-decisions", type=int, default=512)
    p.add_argument("--val-fraction", type=float, default=0.05)
    p.add_argument("--seed", type=int, default=0)
    args = p.parse_args()
    if bool(args.init_from) == bool(args.hidden):
        p.error("give one of --init-from and --hidden")
    torch.manual_seed(args.seed)
    t0 = time.time()
    paths = sorted(Path(args.rows).glob("*.bin"))
    data = load_rows(paths)
    print(
        f"{len(paths)} files: {data.num_decisions} decisions, {data.a.shape[0]} actions ({time.time() - t0:.0f}s)",
        flush=True,
    )
    device = select_device()
    net = (
        QNetwork(TOTAL_FEATURE_COUNT, [int(h) for h in args.hidden.split(",")])
        if args.hidden
        else load_qnetwork_from_safetensors(Path(args.init_from), device)
    )
    model = Clone(net)
    val, tr = split_by_match(data, args.val_fraction, args.seed)
    print(f"  split: {tr.numel()} train / {val.numel()} held-out decisions", flush=True)

    @torch.no_grad()
    def score(m: Clone, epoch: int) -> float:
        m.eval()
        nll, hit = m.nll(data, val)
        m.train()
        print(
            f"  epoch {epoch}: held-out nll {float(nll.mean()):.4f}  agree {float(hit.float().mean()):.1%}"
            f"  [{time.time() - t0:.0f}s]",
            flush=True,
        )
        return float(nll.mean())

    best = score(model, 0)
    fit(
        model,
        tr,
        Schedule(
            epochs=args.epochs,
            batch=args.batch_decisions,
            lr=args.lr,
            weight_decay=args.weight_decay,
            pct_start=0.1,
            clip=5.0,
        ),
        Objective(
            loss=lambda idx: model.nll(data, idx)[0].mean(),
            evaluate=lambda m, e: score(m, e + 1),
            best=best,
            on_best=lambda m: export_play_net(m.net, Path(args.output), "clone"),
        ),
    )
    print(f"Saved {args.output}")


if __name__ == "__main__":
    main()
