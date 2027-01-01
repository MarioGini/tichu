"""The schupf net as a policy: the cards for left, partner and right, drawn one after the other.

Each draw is a softmax over the scores of the cards still in the hand (Dart ``SchupfNet`` with ``--sample-schupf``).
"""

from __future__ import annotations

from typing import TYPE_CHECKING, cast

import torch
from torch.nn import functional

from rl.ppo.ppo_data import CARDS

if TYPE_CHECKING:
    from rl.common.qnet import QNetwork
    from rl.ppo.ppo_data import PpoRows

RECEIVERS = 3  # left, partner, right
SUITS, RANKS = 4, 13


def schupf_inputs(rows: PpoRows, decisions: torch.Tensor) -> torch.Tensor:
    """Return the net's inputs (Dart ``SchupfNet.features``): the hand, who called, the pairs, triplets and fours."""
    hand = rows.h[decisions] < 0  # nothing is played yet: what nobody else holds is in the hand
    counts = hand[:, : SUITS * RANKS].view(-1, SUITS, RANKS).sum(1)
    several = [counts >= least for least in range(2, SUITS + 1)]
    return torch.cat([hand, rows.calls[decisions] > 0, *several], 1).float()


def schupf_log_probs(net: QNetwork, rows: PpoRows, picked: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the log-probability of the passes ``picked`` (in ``rows.call_rows``) and their draws' entropy."""
    decisions = rows.call_rows[picked]
    x = schupf_inputs(rows, decisions)
    scores = cast("torch.Tensor", net(x)).view(-1, RECEIVERS, CARDS)
    free = x[:, :CARDS] > 0
    chosen = rows.chosen[decisions]
    drawn: list[torch.Tensor] = []
    entropies: list[torch.Tensor] = []
    for receiver in range(RECEIVERS):
        card = chosen // CARDS ** (RECEIVERS - 1 - receiver) % CARDS
        logp = functional.log_softmax(scores[:, receiver].masked_fill(~free, -1e9), 1)
        drawn.append(logp.gather(1, card[:, None])[:, 0])
        entropies.append(-(logp.exp() * logp).sum(1))
        free = free.scatter(1, card[:, None], value=False)
    return torch.stack(drawn).sum(0), torch.stack(entropies).sum(0)
