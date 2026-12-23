"""An extra training task for the play net: say who holds each unseen card, read from its second hidden layer.

It makes the layers keep what the schupf and the plays tell about the hands. Only the trainer has this head.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

import torch
from torch import nn

from rl.belief.belief_train import nll
from rl.common.qnet import BELIEF_MARGINALS, QNetwork, linear_layers

if TYPE_CHECKING:
    from rl.ppo.ppo_data import PpoRows

TRUNK = 4  # modules of the play net up to its second hidden layer: linear, ReLU, linear, ReLU


def holder_head(actor: QNetwork) -> nn.Linear:
    """Return a fresh head for ``actor``."""
    return nn.Linear(linear_layers(actor)[1].out_features, BELIEF_MARGINALS)


def holder_loss(actor: QNetwork, head: nn.Linear, rows: PpoRows, idx: torch.Tensor) -> torch.Tensor:
    """Return the mean negative log-likelihood of the unseen cards' holders at the plays ``idx`` (the drawn action)."""
    action = rows.a[rows.starts[idx] + rows.chosen[idx]]
    total, cards = nll(head(actor.net[:TRUNK](torch.cat([rows.s[idx], action], 1).float())), rows.h[idx])
    return total / max(cards, 1)
