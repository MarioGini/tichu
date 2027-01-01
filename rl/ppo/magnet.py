"""The moving magnet: PPO is pulled towards an earlier version of the actor instead of towards uniform play.

An entropy bonus pulls the policy towards uniform for ever, so training settles where the bonus and the reward cancel
(FINDINGS). The magnet is a frozen copy of the actor, mixed with a little uniform play so that no move dies out; every
few chunks the current actor becomes the new magnet, and the policy can sharpen as far as the reward asks
(magnetic mirror descent, Sokota et al. 2023, with a moving magnet as in DeepNash).
"""

from __future__ import annotations

import math
from typing import TYPE_CHECKING

import torch

if TYPE_CHECKING:
    from collections.abc import Callable

    from rl.ppo.ppo_data import PpoRows

CHUNK = 4096  # decisions at once


def mix_uniform(logp: torch.Tensor, group: torch.Tensor, k: int, share: float) -> torch.Tensor:
    """Return the log-probabilities of ``logp`` mixed with ``share`` uniform play over each decision's actions."""
    if share <= 0:
        return logp
    count = torch.zeros(k, device=logp.device).scatter_add_(0, group, torch.ones_like(logp))
    return torch.logaddexp(logp + math.log1p(-share), math.log(share) - count[group].log())


def magnet_log_probs(
    log_probs_of: Callable[[torch.Tensor], tuple[torch.Tensor, torch.Tensor]], rows: PpoRows, share: float
) -> torch.Tensor:
    """Return the magnet's log-probability of every action of every play, in the order of ``rows.a``."""
    plays = rows.plays
    parts = []
    with torch.no_grad():
        for i in range(0, plays.numel(), CHUNK):
            idx = plays[i : i + CHUNK]
            logp, group = log_probs_of(idx)
            parts.append(mix_uniform(logp, group, int(idx.numel()), share))
    # Only plays have actions, so the plays in order cover rows.a.
    return torch.cat(parts) if parts else torch.zeros(0, device=rows.a.device)


def kl_to(logp: torch.Tensor, magnet: torch.Tensor, group: torch.Tensor, k: int) -> torch.Tensor:
    """Return each decision's KL(policy || magnet)."""
    return torch.zeros(k, device=logp.device).scatter_add(0, group, logp.exp() * (logp - magnet))
