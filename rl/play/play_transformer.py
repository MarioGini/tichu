"""Play net on the value net's rank-token trunk (``play_train.py``; Dart: ``lib/agents/nn/play_transformer.dart``).

The value net sees the deal (true holders); the play net decides as the
player, who does not. Both run the same :class:`CardTransformer` trunk; the
play net's card locations are the belief net's probabilities for the cards
it cannot see (``where`` rows sum to 1: mine, left, partner, right, played),
so a trunk trained on one-hot locations starts from the value net.

Seat tokens: the player's own hand structure as in the value net; the hidden
hands' structure is unknown, so their structure input is 0 (seat embedding
and the public seat features carry what is known). The settlement is linear
in the hands, so the soft hands give its expectation.

Play head: for each legal action (and the pass) a point value Q(a), the
round's difference (us minus them, without call bonuses) after the action,
on the value net's scale:

  pooled(a) = sum_t w_t(a) y_t      (w_t: the action's cards of rank token t, / 4)
  Q(a)      = out(relu(query(y_0) + cards(pooled(a)) + action(f(a))))

with y the trunk's token outputs (y_0 the public token, y_t the 14 rank
tokens) and f(a) Dart's 58 action features (``FeatureEncoder.writeActionFeatures``).
One trunk pass scores every action of a decision: the MLP play net (v10)
runs a full pass per action.

The value head stays as an auxiliary output (the position's value for the
player under the beliefs).
"""

from __future__ import annotations

from typing import cast, override

import torch
from torch import nn
from torch.nn import functional

from rl.value import value_inputs as vi
from rl.value.value_transformer import RANKS, STRUCTURE, CardTransformer, Layout

ACTION_FEATURES = 58  # Dart actionFeatureCount
ACTION_TOKENS = RANKS + 1  # 13 rank tokens and the special-card token
HIDDEN = 3  # left, partner, right
PLAYED = slice(56, 112)  # the state features' played-card bitmap (Dart playedOffset)


def where_of(s: torch.Tensor, p: torch.Tensor) -> torch.Tensor:
    """Return each card's location distribution (N, 56, 5) from state features ``s`` and beliefs ``p``.

    ``p`` (N, 56, 3): the belief net's probability that left, partner or right holds the card
    (``holderProbabilities``); only the hidden cards' (neither mine nor played) count.
    """
    mine = s[:, vi.HAND].float()
    played = s[:, PLAYED].float()
    hidden = p.float() * (1 - mine - played).clamp_min(0).unsqueeze(-1)
    return torch.cat([mine.unsqueeze(-1), hidden, played.unsqueeze(-1)], -1)


def play_tokens(s: torch.Tensor, p: torch.Tensor, *, context: bool) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (where (N, 56, 5), seat structure (N, 4, 28), public (N, PUBLIC)) of the player's view."""
    where = where_of(s, p)
    hands = [where[:, :, k] for k in range(1 + HIDDEN)]
    structure = torch.zeros(len(s), 4, STRUCTURE, device=s.device)
    structure[:, 0] = vi.hand_structure(hands[0])
    public = [s[:, vi.TRICK], s[:, vi.SEATS], s[:, vi.SELF], vi.settlement(s, hands)]
    if context:
        public.append(vi.endgame_context(s))
    return where, structure, torch.cat(public, 1)


class PlayTransformer(nn.Module):
    """The rank-token trunk with its value head and a play head (see the module docstring)."""

    def __init__(self, value_outputs: int, layout: Layout, dim: int = 128, layers: int = 4, heads: int = 4) -> None:
        """Build the trunk (the value net's modules, under ``trunk.``) and the play head."""
        super().__init__()
        if not layout.rank_tokens or layout.plays or layout.fate:
            msg = "the play net runs the rank-token layout without plays or fate"
            raise ValueError(msg)
        self.trunk = CardTransformer(value_outputs, layout, dim, layers, heads)
        self.query = nn.Linear(dim, dim)
        self.cards = nn.Linear(dim, dim, bias=False)
        self.action = nn.Linear(ACTION_FEATURES, dim, bias=False)
        self.out = nn.Linear(dim, 1)

    @override
    def forward(
        self, s: torch.Tensor, p: torch.Tensor, w: torch.Tensor, f: torch.Tensor, owner: torch.Tensor
    ) -> tuple[torch.Tensor, torch.Tensor]:
        """Return (value head outputs (N, value_outputs), Q of every action (M,)).

        ``s`` state features, ``p`` beliefs (see :func:`where_of`); the M actions of the batch's decisions back to
        back: ``w`` (M, 14) their cards per rank token / 4, ``f`` (M, 58) their features, ``owner`` (M,) the row of
        each action's decision.
        """
        trunk = self.trunk
        where, structure, public = play_tokens(s, p, context=trunk.layout.context)
        seats = trunk.structure(structure) + trunk.seat.weight.unsqueeze(0)
        lead = torch.cat([trunk.public(public).unsqueeze(1), seats], 1)
        y = trunk.ranked_states(lead, where)
        value = cast("torch.Tensor", trunk.head(y[:, 0]))
        tokens = y[:, lead.shape[1] :]  # (N, 14, dim)
        pooled = (w.float().unsqueeze(-1) * tokens[owner]).sum(1)
        hidden = functional.relu(self.query(y[:, 0])[owner] + self.cards(pooled) + self.action(f.float()))
        return value, cast("torch.Tensor", self.out(hidden))[:, 0]
