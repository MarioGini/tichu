"""Shared by the trainers: training loop, suit augmentation, row files."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, cast

import numpy as np
import torch
from torch import nn

from rl.common.qnet import QNetwork

if TYPE_CHECKING:
    from collections.abc import Callable, Sequence

# One file trains, one is held out.
_MIN_ROW_FILES = 2
REGRESS_BATCH = 512


@dataclass(frozen=True)
class Schedule:
    """AdamW with a one-cycle learning rate."""

    epochs: int
    batch: int
    lr: float
    weight_decay: float = 1e-5
    pct_start: float = 0.3
    clip: float = 0.0  # gradient norm clip (0: off)
    ema: float = 0.0  # evaluate an EMA of the weights with this decay (0: off)


@dataclass(frozen=True)
class Objective[M: nn.Module]:
    """What a batch costs, how an epoch scores (lower is better) and where a new best goes."""

    loss: Callable[[torch.Tensor], torch.Tensor]
    evaluate: Callable[[M, int], float]
    on_best: Callable[[M], None] | None = None
    best: float = float("inf")  # the score to beat, e.g. the starting net's


def fit[M: nn.Module](model: M, train_idx: torch.Tensor, schedule: Schedule, objective: Objective[M]) -> float:
    """Train on shuffled batches of ``train_idx``; leave the best epoch's weights in ``model``; return its score."""
    opt = torch.optim.AdamW(model.parameters(), lr=schedule.lr, weight_decay=schedule.weight_decay)
    steps = (train_idx.numel() + schedule.batch - 1) // schedule.batch
    sched = torch.optim.lr_scheduler.OneCycleLR(
        opt,
        max_lr=schedule.lr,
        total_steps=schedule.epochs * steps,
        pct_start=schedule.pct_start,
    )
    averaged = (
        torch.optim.swa_utils.AveragedModel(
            model,
            multi_avg_fn=torch.optim.swa_utils.get_ema_multi_avg_fn(schedule.ema),
        )
        if schedule.ema > 0
        else None
    )
    best = objective.best
    best_state = {k: v.clone() for k, v in model.state_dict().items()}
    for epoch in range(schedule.epochs):
        model.train()
        order = train_idx[torch.randperm(train_idx.numel(), device=train_idx.device)]
        for i in range(steps):
            batch_loss = objective.loss(order[i * schedule.batch : (i + 1) * schedule.batch])
            opt.zero_grad(set_to_none=True)
            batch_loss.backward()
            if schedule.clip > 0:
                nn.utils.clip_grad_norm_(model.parameters(), schedule.clip)
            opt.step()
            sched.step()
            if averaged is not None:
                averaged.update_parameters(model)
        # AveragedModel.module is a copy of model: the same type.
        net = cast("M", averaged.module) if averaged is not None else model
        net.eval()
        with torch.no_grad():
            score = objective.evaluate(net, epoch)
        if score < best:
            best = score
            best_state = {k: v.clone() for k, v in net.state_dict().items()}
            if objective.on_best is not None:
                objective.on_best(net)
    model.load_state_dict(best_state)
    return best


def centred(values: torch.Tensor, group: torch.Tensor, k: int) -> torch.Tensor:
    """Subtract each group's mean (``group`` in 0..k-1)."""
    sums = torch.zeros(k, dtype=values.dtype, device=values.device).scatter_add_(0, group, values)
    counts = torch.zeros(k, dtype=values.dtype, device=values.device).scatter_add_(0, group, torch.ones_like(values))
    return values - (sums / counts)[group]


def permute_suit_blocks(x: torch.Tensor, perms: torch.Tensor, starts: Sequence[int]) -> torch.Tensor:
    """Relabel the suits of the 4 x 13 card blocks at ``starts``, one permutation per row."""
    idx = perms[:, :, None].expand(-1, 4, 13)
    x = x.clone()
    for start in starts:
        block = x[:, start : start + 52].reshape(-1, 4, 13)
        x[:, start : start + 52] = block.gather(1, idx).reshape(-1, 52)
    return x


def random_suit_perms(k: int, device: torch.device | str = "cpu") -> torch.Tensor:
    """Return ``k`` random suit permutations (k, 4)."""
    return torch.argsort(torch.rand(k, 4, device=device), dim=1)


def expand(pattern: str) -> list[Path]:
    """Return the files matching a glob pattern (relative or absolute), sorted."""
    path = Path(pattern)
    if path.is_absolute():
        return sorted(Path(path.anchor).glob(str(path.relative_to(path.anchor))))
    return sorted(Path().glob(pattern))


def load_rows(
    pattern: str,
    keys: str,
    val_files: int,
    device: torch.device,
    columns: dict[str, int] | None = None,
) -> tuple[int, dict[str, torch.Tensor], dict[str, torch.Tensor]]:
    """Load ``keys`` of the ``.npz`` row files: (file count, train, held-out = the first ``val_files`` files).

    ``columns`` keeps only the first n columns of a key (memory: a net that reads part of a wide column).
    """
    keep = columns or {}
    files = expand(pattern)
    if len(files) < _MIN_ROW_FILES:
        msg = "need at least two files (one is held out)"
        raise SystemExit(msg)
    parts = [np.load(f) for f in files]
    nval = max(1, min(val_files, len(files) - 1))

    def cat(ps: list[np.lib.npyio.NpzFile]) -> dict[str, torch.Tensor]:
        # Fill one preallocated array per key: peak memory stays at the result's size.
        sizes = [len(d["v"]) for d in ps]
        out = {}
        for k in keys:
            first = ps[0][k]
            width = first.shape[1:2] if k not in keep else (keep[k],)
            arr = np.empty((sum(sizes), *width, *first.shape[2:]), first.dtype)
            at = 0
            for d, n in zip(ps, sizes, strict=True):
                arr[at : at + n] = d[k][:, : keep[k]] if k in keep else d[k]
                at += n
            out[k] = torch.from_numpy(arr).to(device)
        return out

    return len(files), cat(parts[nval:]), cat(parts[:nval])


@dataclass(frozen=True)
class Recipe:
    """A small regression net: hidden sizes, epochs, Adam learning rate, seed."""

    hidden: list[int]
    epochs: int
    lr: float
    seed: int


def regress(x: torch.Tensor, y: torch.Tensor, recipe: Recipe) -> tuple[QNetwork, float]:
    """Fit an MLP to ``y`` by MSE (10 % held out); return the best epoch's net and its held-out MSE."""
    torch.manual_seed(recipe.seed)
    model = QNetwork(x.shape[1], recipe.hidden)
    opt = torch.optim.Adam(model.parameters(), lr=recipe.lr, weight_decay=1e-4)
    perm = torch.from_numpy(np.random.default_rng(recipe.seed).permutation(x.shape[0]))
    n_val = max(1, x.shape[0] // 10)
    val, tr = perm[:n_val], perm[n_val:]
    best, best_state = float("inf"), None
    for _ in range(recipe.epochs):
        model.train()
        order = tr[torch.randperm(tr.numel())]
        for i in range(0, order.numel(), REGRESS_BATCH):
            idx = order[i : i + REGRESS_BATCH]
            loss = nn.functional.mse_loss(model(x[idx]).squeeze(-1), y[idx])
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
        model.eval()
        with torch.no_grad():
            mse = float(nn.functional.mse_loss(model(x[val]).squeeze(-1), y[val]))
        if mse < best:
            best, best_state = mse, {k: v.clone() for k, v in model.state_dict().items()}
    if best_state is not None:
        model.load_state_dict(best_state)
    return model, best
