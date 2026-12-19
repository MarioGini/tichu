"""Perfect-information ("oracle") baselines, as in PerfectDou.

A baseline B(x, other hands) fitted to the round result removes card luck from the target; it does
not depend on the action, so R - B keeps action comparisons unbiased. The policy never sees it.
"""

from __future__ import annotations

import numpy as np
import torch

from rl.common.training import Recipe, regress

CARDS = 56
ORACLE_SIZE = 3 * CARDS
BASELINE_HIDDEN = [128, 64]
BASELINE_EPOCHS = 10


def oracle_onehot(oracle: list[list[int]] | None) -> np.ndarray:
    """One-hot the other hands ``[[left], [partner], [right]]`` (zeros when absent)."""
    out = np.zeros(ORACLE_SIZE, dtype=np.float32)
    for block, slots in enumerate((oracle or [])[:3]):
        for s in slots:
            if 0 <= s < CARDS:
                out[block * CARDS + s] = 1.0
    return out


def fit_baseline(x: torch.Tensor, y: torch.Tensor, *, seed: int = 0, label: str = "baseline") -> torch.Tensor:
    """Fit B(x) ≈ y; return out-of-fold predictions (2 folds: no row sees its own outcome)."""
    n = x.shape[0]
    perm = torch.from_numpy(np.random.default_rng(seed).permutation(n))
    folds = [perm[: n // 2], perm[n // 2 :]]
    pred = torch.empty(n)
    for k in range(2):
        train_idx, pred_idx = folds[1 - k], folds[k]
        model, _ = regress(x[train_idx], y[train_idx], Recipe(BASELINE_HIDDEN, BASELINE_EPOCHS, 1e-3, seed + k))
        with torch.no_grad():
            pred[pred_idx] = model(x[pred_idx]).squeeze(-1)
    resid = y - pred
    explained = 100 * (1 - float(resid.var()) / max(float(y.var()), 1e-8))
    print(f"  [{label}] oracle baseline explains {explained:.1f}% of variance", flush=True)
    return pred
