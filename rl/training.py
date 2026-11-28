"""What the trainers share: the training loop, the suit-permutation
augmentation and the row-file loader."""

from __future__ import annotations

import glob
from collections.abc import Callable, Sequence

import numpy as np
import torch
import torch.nn as nn


def fit(
    model: nn.Module,
    train_idx: torch.Tensor,
    *,
    epochs: int,
    batch: int,
    lr: float,
    loss: Callable[[torch.Tensor], torch.Tensor],
    evaluate: Callable[[nn.Module, int], float],
    weight_decay: float = 1e-5,
    pct_start: float = 0.3,
    clip: float = 0.0,
    ema: float = 0.0,
    best: float = float("inf"),
    on_best: Callable[[nn.Module], None] | None = None,
) -> float:
    """AdamW with a one-cycle schedule over shuffled batches of ``train_idx``.

    ``loss(idx)`` is the training loss of one batch. After every epoch,
    ``evaluate(net, epoch)`` scores the net on held-out data (lower is
    better, no gradients). Every new best is passed to ``on_best`` (export
    it there, so a run stopped mid-way keeps it). ``best`` is the score to
    beat (e.g. the starting net's). ``ema`` > 0 evaluates an exponential
    moving average of the weights instead of the weights. At the end
    ``model`` holds the best weights (its own starting weights if no epoch
    beat ``best``). Returns the best score."""
    opt = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=weight_decay)
    steps = (train_idx.numel() + batch - 1) // batch
    sched = torch.optim.lr_scheduler.OneCycleLR(
        opt, max_lr=lr, total_steps=epochs * steps, pct_start=pct_start
    )
    averaged = torch.optim.swa_utils.AveragedModel(
        model, multi_avg_fn=torch.optim.swa_utils.get_ema_multi_avg_fn(ema)
    ) if ema > 0 else None
    best_state = {k: v.clone() for k, v in model.state_dict().items()}
    for epoch in range(epochs):
        model.train()
        order = train_idx[torch.randperm(train_idx.numel(), device=train_idx.device)]
        for i in range(steps):
            batch_loss = loss(order[i * batch : (i + 1) * batch])
            opt.zero_grad(set_to_none=True)
            batch_loss.backward()
            if clip > 0:
                nn.utils.clip_grad_norm_(model.parameters(), clip)
            opt.step()
            sched.step()
            if averaged is not None:
                averaged.update_parameters(model)
        net = averaged.module if averaged is not None else model
        net.eval()
        with torch.no_grad():
            score = evaluate(net, epoch)
        if score < best:
            best = score
            best_state = {k: v.clone() for k, v in net.state_dict().items()}
            if on_best is not None:
                on_best(net)
    model.load_state_dict(best_state)
    return best


def centred(values: torch.Tensor, group: torch.Tensor, k: int) -> torch.Tensor:
    """``values`` minus the mean of their group (``group`` in 0..k-1): the
    per-decision advantage over a decision's candidates."""
    sums = torch.zeros(k, dtype=values.dtype, device=values.device).scatter_add_(0, group, values)
    counts = torch.zeros(k, dtype=values.dtype, device=values.device).scatter_add_(0, group, torch.ones_like(values))
    return values - (sums / counts)[group]


def permute_suit_blocks(x: torch.Tensor, perms: torch.Tensor, starts: Sequence[int]) -> torch.Tensor:
    """``x`` with the 4 x 13 (suit x rank) card blocks at ``starts``
    relabelled by the suit permutations ``perms`` (one row of 4 per row of
    ``x``). The game is suit-symmetric: a random relabelling is free
    augmentation."""
    idx = perms[:, :, None].expand(-1, 4, 13)
    x = x.clone()
    for start in starts:
        block = x[:, start : start + 52].reshape(-1, 4, 13)
        x[:, start : start + 52] = block.gather(1, idx).reshape(-1, 52)
    return x


def random_suit_perms(k: int, device: torch.device | str = "cpu") -> torch.Tensor:
    """``k`` random suit permutations (k, 4)."""
    return torch.argsort(torch.rand(k, 4, device=device), dim=1)


def load_rows(
    pattern: str, keys: str, val_files: int, device: torch.device
) -> tuple[int, dict[str, torch.Tensor], dict[str, torch.Tensor]]:
    """The ``keys`` arrays of the ``.npz`` row files matching ``pattern``:
    (file count, train, held-out). The first ``val_files`` files are held
    out (whole files: whole matches). Arrays keep their stored dtype
    (float16 states, int8 holders) and move to ``device`` once."""
    files = sorted(glob.glob(pattern))
    if len(files) < 2:
        raise SystemExit("need at least two files (one is held out)")
    parts = [np.load(f) for f in files]
    nval = max(1, min(val_files, len(files) - 1))

    def cat(ps) -> dict[str, torch.Tensor]:
        return {k: torch.from_numpy(np.concatenate([d[k] for d in ps])).to(device) for k in keys}

    return len(files), cat(parts[nval:]), cat(parts[:nval])
