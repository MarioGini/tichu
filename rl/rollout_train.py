#!/usr/bin/env python3
"""Rollout policy iteration: fit the play Q-net on exact all-action values.

Data: ``headless --rollout-rate=p`` (every legal action played out on the same deal). The net learns
per-decision advantages, so card luck never enters the loss.

  rl/.venv/bin/python rl/rollout_train.py --jsonl=a.jsonl,b.jsonl \
      --init-from=assets/bots/tichu_q_v10.safetensors --output=rl/outputs/rollout_policy.safetensors
"""

from __future__ import annotations

import argparse
import json
import re
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, cast, override

import numpy as np
import torch
from torch import nn

from data_upgrade import upgrade
from qnet import (
    BELIEF_PREFIX,
    QNetwork,
    carries_belief,
    embed_belief,
    export_safetensors,
    gather_batch_indices,
    layer_sizes,
    load_mlp,
    load_qnetwork_from_safetensors,
    select_device,
)
from schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, LEGACY_ACTION_FEATURE_COUNT, SPEC, TOTAL_FEATURE_COUNT
from training import Objective, Schedule, centred, fit, permute_suit_blocks, random_suit_perms

SCALE = 100.0
# --belief-net: holder probabilities (56 cards x left / partner / right) after the state.
BELIEF_COUNT = 56 * 3
HAND_OFFSET = 0
PLAYED_OFFSET = 56
# Old caches have no match ids: blocks of this many decisions stand in for matches.
OLD_CACHE_GAME_BLOCK = 256
# A decision needs two labelled actions to have an advantage.
MIN_LABELLED = 2
EVAL_CHUNK = 65536


@dataclass
class RolloutData:
    """Decisions (state once, float16) with their labelled actions (one row each)."""

    s: torch.Tensor  # (D, ACTION_OFFSET) float16
    a: torch.Tensor  # (rows, ACTION_FEATURE_COUNT) float16
    q: torch.Tensor  # (rows,) round point difference / SCALE
    starts: torch.Tensor  # (D + 1,) long
    chosen: torch.Tensor  # (D,) row of the behaviour action, -1 = unlabelled
    explore: torch.Tensor  # (D,) bool
    game: torch.Tensor  # (D,) long match id
    weight: torch.Tensor  # (D,) float32 loss weight (recency)
    pos: torch.Tensor | None = None  # (D, 2) int32 (round, step) in the game record, -1 = none

    @property
    def num_decisions(self) -> int:
        """Number of decisions."""
        return int(self.starts.numel() - 1)


# Unrecoverable feature groups seen while loading -> file names (reported once).
_MISSING: dict[str, list[str]] = {}


def _labels(row: dict[str, Any]) -> list[float | None]:
    """Return the action labels (with --rollout-worlds: the mean over the real and re-dealt worlds)."""
    q = row["q_rollout"]
    worlds = row.get("q_rollout_worlds")
    if not worlds:
        return [None if v is None else float(v) for v in q]
    return [
        None
        if v is None
        else (v + sum(w[i] for w in worlds if w[i] is not None)) / (1 + sum(1 for w in worlds if w[i] is not None))
        for i, v in enumerate(q)
    ]


def _upgraded(d: dict[str, Any], path: Path) -> dict[str, Any]:
    d, notes = upgrade(d)
    for n in notes:
        _MISSING.setdefault(n, []).append(path.name)
    return d


def _parse_jsonl(path: Path, max_decisions: int) -> dict[str, Any]:
    cols: dict[str, list[Any]] = {k: [] for k in ("s", "a", "q", "len", "chosen", "explore", "game", "pos")}
    with path.open("r", encoding="utf-8") as fh:
        for line in fh:
            if '"q_rollout"' not in line:
                continue
            row = json.loads(line)
            q = _labels(row)
            keep = [i for i, v in enumerate(q) if v is not None]
            if len(keep) < MIN_LABELLED:
                continue
            c = int(row["legal_play_chosen_index"])
            cols["s"].append(np.asarray(row["state_features"], dtype=np.float16))
            cols["a"].append(np.asarray(row["legal_play_action_features"], dtype=np.float16)[keep])
            cols["q"].append(np.asarray([q[i] for i in keep], dtype=np.float32) / SCALE)
            cols["chosen"].append(keep.index(c) if c in keep else -1)
            cols["explore"].append(bool(row.get("explore")))
            cols["game"].append(int(row.get("episode", 0)))
            cols["pos"].append((int(row.get("round", -1)), int(row.get("step", -1))))
            cols["len"].append(len(keep))
            if max_decisions and len(cols["len"]) >= max_decisions:
                break
    starts = np.zeros(len(cols["len"]) + 1, dtype=np.int64)
    np.cumsum(cols["len"], out=starts[1:])
    ch = np.asarray(cols["chosen"], dtype=np.int64)
    d = {
        "s": np.stack(cols["s"]),
        "a": np.concatenate(cols["a"]),
        "q": np.concatenate(cols["q"]),
        "starts": starts,
        "chosen": np.where(ch >= 0, starts[:-1] + ch, -1),
        "explore": np.asarray(cols["explore"], dtype=bool),
        "game": np.asarray(cols["game"], dtype=np.int64),
        "pos": np.asarray(cols["pos"], dtype=np.int32).reshape(-1, 2),
    }
    return _upgraded(d, path)


def _read_npz(path: Path) -> dict[str, Any]:
    """Read an npz cache (old full-row caches are split into state and action)."""
    d = dict(np.load(path))
    if "x" in d:  # layout <= v6: one full input row per action
        starts, x = d["starts"], d["x"]
        cut = x.shape[1] - LEGACY_ACTION_FEATURE_COUNT
        d = {
            "s": x[starts[:-1], :cut].astype(np.float16),
            "a": x[:, cut:].astype(np.float16),
            "q": d["q"],
            "starts": starts,
            "chosen": d["chosen"],
            "explore": d["explore"],
        }
    d = _upgraded(d, path)
    if "game" not in d:
        d["game"] = np.arange(len(d["chosen"]), dtype=np.int64) // OLD_CACHE_GAME_BLOCK
    return d


def file_iteration(path: Path) -> int | None:
    """Return the rollout_loop iteration of an ``itNN_<kind>.npz`` file."""
    m = re.match(r"it(\d+)_", path.name)
    return int(m.group(1)) if m else None


def _sizes(path: Path, max_decisions: int) -> tuple[int, int, dict[str, Any] | None]:
    """Return (decisions, rows, the parsed data unless it is a new-style npz read later)."""
    if path.suffix == ".npz":
        with np.load(path) as z:
            if "x" not in z.files:
                return len(z["chosen"]), int(z["starts"][-1]), None
    d = _read_npz(path) if path.suffix == ".npz" else _parse_jsonl(path, max_decisions)
    return len(d["chosen"]), int(d["starts"][-1]), d


@dataclass
class _Builder:
    """Copies files one by one into arrays allocated once (peak memory: data + one file)."""

    s: np.ndarray
    a: np.ndarray
    q: np.ndarray
    cols: dict[str, list[np.ndarray]] = field(
        default_factory=lambda: {
            "starts": [np.zeros(1, dtype=np.int64)],
            "chosen": [],
            "explore": [],
            "game": [],
            "weight": [],
            "pos": [],
        }
    )
    rows: int = 0
    decisions: int = 0
    games: int = 0

    def add(self, d: dict[str, Any], weight: float) -> None:
        """Append one file's data with loss weight ``weight``."""
        k, r = len(d["chosen"]), int(d["starts"][-1])
        self.s[self.decisions : self.decisions + k] = d["s"]
        self.a[self.rows : self.rows + r] = d["a"]
        self.q[self.rows : self.rows + r] = d["q"]
        self.cols["starts"].append(d["starts"][1:] + self.rows)
        self.cols["chosen"].append(np.where(d["chosen"] >= 0, d["chosen"] + self.rows, -1))
        self.cols["explore"].append(d["explore"])
        self.cols["pos"].append(d["pos"] if "pos" in d else np.full((k, 2), -1, np.int32))
        g = np.unique(d["game"], return_inverse=True)[1].astype(np.int64)
        self.cols["game"].append(g + self.games)
        self.games += int(g.max()) + 1 if g.size else 0
        self.cols["weight"].append(np.full(k, weight, dtype=np.float32))
        self.rows += r
        self.decisions += k

    def finish(self) -> RolloutData:
        """Return the loaded data."""
        c = {k: torch.from_numpy(np.concatenate(v)) for k, v in self.cols.items()}
        return RolloutData(
            torch.from_numpy(self.s),
            torch.from_numpy(self.a),
            torch.from_numpy(self.q),
            c["starts"],
            c["chosen"],
            c["explore"],
            c["game"],
            c["weight"],
            c["pos"],
        )


def load(paths: list[Path], *, max_decisions: int = 0, recency: float = 1.0) -> RolloutData:
    """Load rollout rows from bc-jsonl files or ``.npz`` caches.

    A file of rollout_loop iteration k gets loss weight ``recency ** (newest - k)``.
    """
    its = [file_iteration(p) for p in paths]
    newest = max((i for i in its if i is not None), default=0)
    sizes = [_sizes(p, max_decisions) for p in paths]
    builder = _Builder(
        np.empty((sum(n for n, _, _ in sizes), ACTION_OFFSET), np.float16),
        np.empty((sum(r for _, r, _ in sizes), ACTION_FEATURE_COUNT), np.float16),
        np.empty(sum(r for _, r, _ in sizes), np.float32),
    )
    for (_, _, parsed), p, it in zip(sizes, paths, its, strict=True):
        builder.add(parsed if parsed is not None else _read_npz(p), 1.0 if it is None else recency ** (newest - it))
    for what, names in _MISSING.items():
        print(f"  note: {len(names)} file(s) predate the features '{what}' (zeros)", flush=True)
    _MISSING.clear()
    return builder.finish()


def save_npz(data: RolloutData, path: Path) -> None:
    """Write a compressed cache of parsed rows (JSON parsing dominates load time)."""
    np.savez_compressed(
        path,
        s=data.s.numpy(),
        a=data.a.numpy(),
        q=data.q.numpy(),
        starts=data.starts.numpy(),
        chosen=data.chosen.numpy(),
        explore=data.explore.numpy(),
        game=data.game.numpy().astype(np.int32),
        schema_version=np.int16(SPEC.version),
        **({"pos": data.pos.numpy().astype(np.int32)} if data.pos is not None else {}),
    )


def permute_suits(s: torch.Tensor) -> torch.Tensor:
    """Relabel the suits of each decision's hand and played bitmaps at random."""
    return permute_suit_blocks(s, random_suit_perms(s.shape[0], s.device), (HAND_OFFSET, PLAYED_OFFSET))


class BeliefQNetwork(nn.Module):
    """The play net fed ``[state, belief(state), action]`` by a frozen belief net (Dart ``BeliefModel``)."""

    belief: QNetwork

    def __init__(self, q: QNetwork, belief: QNetwork) -> None:
        """Wrap play net ``q`` (exported, carrying ``belief``) and belief net ``belief`` (frozen)."""
        super().__init__()
        self.net = q.net
        self.belief = belief
        for p in self.belief.parameters():
            p.requires_grad = False

    @torch.no_grad()
    def with_belief(self, s: torch.Tensor) -> torch.Tensor:
        """Append the belief's holder probabilities to the states."""
        logits = cast("torch.Tensor", self.belief(s))
        # The marginals come first; a net with structure heads has more outputs.
        p = torch.softmax(logits[:, :BELIEF_COUNT].reshape(len(s), 56, 3), -1).reshape(len(s), BELIEF_COUNT)
        return torch.cat([s, p], 1)

    @override
    def forward(self, x: torch.Tensor) -> torch.Tensor:
        """Apply the play net."""
        return cast("torch.Tensor", self.net(x))


def load_belief_net(path: Path, *, carried: bool = False) -> QNetwork:
    """Load a belief net (``belief_train.py``), or with ``carried`` the one the play net at ``path`` carries."""
    net = load_mlp(path, BELIEF_PREFIX if carried else "")
    sizes = layer_sizes(net)
    if sizes[0] != ACTION_OFFSET or sizes[-1] < BELIEF_COUNT:
        msg = f"{path}: belief net layer sizes {sizes}"
        raise ValueError(msg)
    return net.eval()


def _linear(model: QNetwork) -> list[nn.Linear]:
    return [m for m in model.net if isinstance(m, nn.Linear)]


def add_belief_inputs(q: QNetwork) -> QNetwork:
    """Return ``q`` with zero-weight belief inputs after the state (plays like ``q``)."""
    old = _linear(q)
    wide = QNetwork(old[0].in_features + BELIEF_COUNT, [m.out_features for m in old[:-1]])
    with torch.no_grad():
        for i, (o, n) in enumerate(zip(old, _linear(wide), strict=True)):
            n.bias.copy_(o.bias)
            if i == 0:
                n.weight.zero_()
                n.weight[:, :ACTION_OFFSET] = o.weight[:, :ACTION_OFFSET]
                n.weight[:, ACTION_OFFSET + BELIEF_COUNT :] = o.weight[:, ACTION_OFFSET:]
            else:
                n.weight.copy_(o.weight)
    return wide


def _state_inputs(model: nn.Module, s: torch.Tensor) -> torch.Tensor:
    return model.with_belief(s) if isinstance(model, BeliefQNetwork) else s


def batch_loss(model: nn.Module, data: RolloutData, idx: torch.Tensor, huber: float) -> torch.Tensor:
    """Return the recency-weighted Huber loss of the centred outputs vs. the centred labels."""
    rows, group, _ = gather_batch_indices(idx, data.starts)
    k = int(idx.numel())
    st = _state_inputs(model, permute_suits(data.s[idx].float()))
    out = cast("torch.Tensor", model(torch.cat([st[group], data.a[rows].float()], dim=1))).squeeze(-1)
    per_row = nn.functional.huber_loss(
        centred(out, group, k),
        centred(data.q[rows], group, k),
        delta=huber,
        reduction="none",
    )
    w = data.weight[idx][group]
    return (per_row * w).sum() / w.sum()


def _predict(model: nn.Module, data: RolloutData, idx: torch.Tensor, rows: torch.Tensor) -> torch.Tensor:
    _, group, _ = gather_batch_indices(idx, data.starts)
    return torch.cat(
        [
            cast(
                "torch.Tensor",
                model(
                    torch.cat(
                        [
                            _state_inputs(model, data.s[idx[group[i : i + EVAL_CHUNK]]].float()),
                            data.a[rows[i : i + EVAL_CHUNK]].float(),
                        ],
                        dim=1,
                    )
                ),
            ).squeeze(-1)
            for i in range(0, rows.numel(), EVAL_CHUNK)
        ]
    )


@torch.no_grad()
def evaluate(model: nn.Module, data: RolloutData, idx: torch.Tensor) -> dict[str, float]:
    """Return the greedy policy's value on held-out decisions, in round points."""
    rows, group, offset = gather_batch_indices(idx, data.starts)
    out = _predict(model, data, idx, rows)
    k = int(idx.numel())
    is_best = out >= torch.full((k,), float("-inf")).scatter_reduce(0, group, out, reduce="amax")[group] - 1e-9
    chosen = data.chosen[idx]
    has = (chosen >= 0) & ~data.explore[idx]
    agree = is_best[(offset + chosen - data.starts[idx]).clamp(0, rows.numel() - 1)]
    q = data.q[rows]
    greedy = torch.zeros(k).scatter_add_(0, group, q * is_best) / torch.zeros(k).scatter_add_(0, group, is_best.float())
    mean_q = torch.zeros(k).scatter_add_(0, group, q) / (data.starts[idx + 1] - data.starts[idx]).float()
    oracle = torch.full((k,), float("-inf")).scatter_reduce(0, group, q, reduce="amax")
    beh = data.q[chosen.clamp_min(0)]
    return {
        "agree": float(agree[has].float().mean()),
        "gain_pts": float(((greedy - beh)[has]).mean() * SCALE),
        "vs_uniform_pts": float((greedy - mean_q).mean() * SCALE),
        "clairvoyant_pts": float(((oracle - beh)[has]).mean() * SCALE),
        "mse": float(nn.functional.mse_loss(centred(out, group, k), centred(q, group, k))),
        "var": float(centred(q, group, k).var()),
    }


def widen_hidden(model: QNetwork, sizes: list[int], seed: int = 0) -> QNetwork:
    """Widen every hidden layer, keeping the function (new units: small in, zero out)."""
    old = _linear(model)
    if len(sizes) != len(old) - 1:
        msg = f"--widen-hidden needs {len(old) - 1} sizes, got {sizes}"
        raise ValueError(msg)
    gen = torch.Generator().manual_seed(seed)
    wide = QNetwork(old[0].in_features, sizes)
    new = _linear(wide)
    with torch.no_grad():
        for o, n in zip(old, new, strict=True):
            if n.out_features < o.out_features:
                msg = "--widen-hidden can only grow layers"
                raise ValueError(msg)
            n.weight.zero_()
            n.bias.zero_()
            if n is not new[-1]:
                extra = n.out_features - o.out_features
                fan_in = n.in_features
                n.weight[o.out_features :, :] = torch.randn(extra, fan_in, generator=gen) * (0.5 / fan_in**0.5)
            n.weight[: o.out_features, : o.in_features] = o.weight
            n.bias[: o.out_features] = o.bias
    return wide


def split_by_match(data: RolloutData, val_fraction: float, seed: int) -> tuple[torch.Tensor, torch.Tensor]:
    """Return (held-out, shuffled train) decisions, whole matches on either side."""
    rng = np.random.default_rng(seed)
    val_games = torch.from_numpy(rng.random(int(data.game.max()) + 1) < val_fraction)
    is_val = val_games[data.game]
    if not bool(is_val.any()):
        is_val[0] = True
    val = torch.nonzero(is_val).squeeze(1)
    tr = torch.nonzero(~is_val).squeeze(1)
    return val, tr[torch.from_numpy(rng.permutation(tr.numel()))]


def export_play_net(model: QNetwork | BeliefQNetwork, path: Path, decisions: int) -> None:
    """Write the play net for Dart, carrying its belief net when it reads one."""
    export_safetensors(
        model,
        path,
        target_std=SCALE,
        metadata={
            "algorithm": "rollout_pi",
            "architecture": layer_sizes(model),
            "belief_inputs": str(BELIEF_COUNT if isinstance(model, BeliefQNetwork) else 0),
            "decisions": str(decisions),
        },
    )
    if isinstance(model, BeliefQNetwork):
        embed_belief(path, model.belief)


def play_net(args: argparse.Namespace, device: torch.device) -> QNetwork | BeliefQNetwork:
    """Return the play net to train: new, or ``--init-from`` (with the belief it carries, or ``--belief-net``)."""
    if args.hidden:
        model = QNetwork(TOTAL_FEATURE_COUNT, [int(h) for h in args.hidden.split(",")])
    else:
        model = load_qnetwork_from_safetensors(
            Path(args.init_from),
            device,
            belief_inputs=BELIEF_COUNT,
        )
        if args.widen_hidden:
            model = widen_hidden(model, [int(h) for h in args.widen_hidden.split(",")], args.seed)
    # A play net with belief inputs keeps the belief it carries; --belief-net
    # adds belief inputs to a plain one.
    carried = not args.hidden and carries_belief(Path(args.init_from))
    if carried and args.belief_net:
        msg = f"{args.init_from} carries its belief net: no --belief-net"
        raise SystemExit(msg)
    if not carried and not args.belief_net:
        if layer_sizes(model)[0] != TOTAL_FEATURE_COUNT:
            msg = f"{args.init_from} has belief inputs but carries no belief net: pass --belief-net"
            raise SystemExit(msg)
        return model
    if layer_sizes(model)[0] == TOTAL_FEATURE_COUNT:
        model = add_belief_inputs(model)
    path = Path(args.init_from if carried else args.belief_net)
    return BeliefQNetwork(model, load_belief_net(path, carried=carried))


def _fmt(m: dict[str, float]) -> str:
    return "  ".join(f"{k}={v:.3f}" for k, v in m.items())


def train(args: argparse.Namespace) -> dict[str, float]:
    """Run one policy-iteration step; return the exported net's held-out metrics."""
    device = select_device()
    torch.manual_seed(args.seed)
    t0 = time.time()
    data = load([Path(p) for p in args.jsonl.split(",") if p], recency=args.recency)
    if args.save_cache:
        save_npz(data, Path(args.save_cache))
    if args.zero_action_features:  # ablation: these inputs stay 0
        lo, hi = (int(x) for x in args.zero_action_features.split(":"))
        data.a[:, lo:hi] = 0
    d = data.num_decisions
    print(f"rollout data: decisions={d} rows={data.a.shape[0]} ({time.time() - t0:.0f}s)", flush=True)
    model = play_net(args, device)
    # Held out by match: one round's decisions share the deal (most of the label noise).
    val, tr = split_by_match(data, args.val_fraction, args.seed)
    print(f"  split: {tr.numel()} train / {val.numel()} held-out decisions ({int(data.game.max()) + 1} matches)")
    m0 = evaluate(model, data, val)
    print("  start: " + _fmt(m0), flush=True)
    # The starting net is epoch 0, unless --allow-worse (its held-out score is in-sample).
    best = float("inf") if args.allow_worse else -m0["vs_uniform_pts"]
    metrics = m0

    def evaluate_epoch(net: QNetwork | BeliefQNetwork, epoch: int) -> float:
        nonlocal best, metrics
        m = evaluate(net, data, val)
        print(f"  epoch {epoch + 1}/{args.epochs} {_fmt(m)}  [{time.time() - t0:.0f}s]", flush=True)
        if -m["vs_uniform_pts"] < best:
            best, metrics = -m["vs_uniform_pts"], m
        return -m["vs_uniform_pts"]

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
            ema=args.ema,
        ),
        Objective(
            loss=lambda idx: batch_loss(model, data, idx, args.huber),
            evaluate=evaluate_epoch,
            best=best,
            on_best=lambda net: export_play_net(net, Path(args.output), d),  # a stopped run keeps it
        ),
    )
    export_play_net(model, Path(args.output), d)
    print(f"Saved {args.output}  {_fmt(metrics)}")
    return metrics


def main() -> None:
    """Parse the arguments and train."""
    p = argparse.ArgumentParser(description="Rollout policy-iteration step for the play net")
    p.add_argument("--jsonl", required=True, help="comma-separated rollout jsonl files")
    p.add_argument("--init-from", default="")
    p.add_argument("--hidden", default="", help="train a fresh net of this size instead of --init-from")
    p.add_argument("--widen-hidden", default="", help="grow --init-from's hidden layers to these sizes")
    p.add_argument("--output", required=True)
    p.add_argument("--allow-worse", action="store_true", help="export the best epoch even if the start scores higher")
    p.add_argument("--zero-action-features", default="", help="lo:hi action-feature columns set to 0 (ablation)")
    p.add_argument("--epochs", type=int, default=4, help="held-out gain peaks after 3-4 epochs")
    p.add_argument("--lr", type=float, default=3e-4)
    p.add_argument("--weight-decay", type=float, default=1e-4)
    p.add_argument("--batch-decisions", type=int, default=256)
    p.add_argument("--huber", type=float, default=2.0)
    p.add_argument("--val-fraction", type=float, default=0.1)
    p.add_argument("--save-cache", default="", help="write the parsed rows to this .npz")
    p.add_argument("--ema", type=float, default=0.999, help="EMA decay of the exported weights (0 = off)")
    p.add_argument("--recency", type=float, default=0.8, help="loss weight factor per iteration of age (1 = equal)")
    p.add_argument("--belief-net", default="", help="feed this belief net's holder probabilities to the play net")
    p.add_argument("--seed", type=int, default=0)
    train(p.parse_args())


if __name__ == "__main__":
    main()
