"""Card-set transformer for the value net (``value_train.py --arch transformer``; Python only, not in Dart).

Tokens, each a ``dim``-vector:

- 56 card tokens: a learned embedding per card (rank and suit) plus one per
  location: my hand, left, partner, right (true holders), or played.
- 4 seat tokens (me, left, partner, right): the hand's structure
  (``value_inputs.hand_structure``, 28) projected, plus a seat embedding.
- 1 public token: trick, seats, self and the settlement
  (``value_inputs.settlement``) projected. Its output feeds the head.

Attention lets every card relate to every other (what beats what, who holds
the stoppers) with weights shared over cards and seats, where a flat MLP
learns each relation per card and seat.
"""

from __future__ import annotations

import torch
from torch import nn
from torch.nn import functional

import value_inputs as vi

CARDS = 56
LOCATIONS = 5  # mine, left, partner, right, played (absent cards: played)
STRUCTURE = 28
PUBLIC = (vi.TRICK.stop - vi.TRICK.start) + (vi.SEATS.stop - vi.SEATS.start) + (vi.SELF.stop - vi.SELF.start) + 19


def tokens(s: torch.Tensor, h: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (card locations (N, 56) long, seat structure (N, 4, 28), public (N, PUBLIC)) of a batch."""
    onehot = functional.one_hot(h.long().clamp_min(0), 3).float() * (h >= 0).unsqueeze(-1).float()
    hands = [s[:, vi.HAND], *(onehot[:, :, k] for k in range(3))]
    loc = torch.full(h.shape, 4, dtype=torch.long, device=h.device)
    for k, hand in enumerate(hands):
        loc = torch.where(hand > 0, k, loc)
    structure = torch.stack([vi.hand_structure(x) for x in hands], 1)
    public = torch.cat([s[:, vi.TRICK], s[:, vi.SEATS], s[:, vi.SELF], vi.settlement(s, hands)], 1)
    return loc, structure, public


class CardTransformer(nn.Module):
    """Transformer encoder over card, seat and public tokens; ``outputs`` from the public token."""

    def __init__(self, outputs: int, dim: int = 128, layers: int = 4, heads: int = 4) -> None:
        """Build the embeddings, the encoder and the head."""
        super().__init__()
        self.card = nn.Embedding(CARDS, dim)
        self.location = nn.Embedding(LOCATIONS, dim)
        self.seat = nn.Embedding(4, dim)
        self.structure = nn.Linear(STRUCTURE, dim)
        self.public = nn.Linear(PUBLIC, dim)
        layer = nn.TransformerEncoderLayer(dim, heads, 2 * dim, dropout=0.0, batch_first=True, norm_first=True)
        self.encoder = nn.TransformerEncoder(layer, layers)
        self.norm = nn.LayerNorm(dim)
        self.head = nn.Sequential(nn.Linear(dim, dim), nn.ReLU(), nn.Linear(dim, outputs))

    def forward(self, s: torch.Tensor, h: torch.Tensor) -> torch.Tensor:
        """Return the head's outputs for float state features ``s`` and holders ``h``."""
        loc, structure, public = tokens(s, h)
        n = len(s)
        cards = self.card.weight.unsqueeze(0).expand(n, -1, -1) + self.location(loc)
        seats = self.structure(structure) + self.seat.weight.unsqueeze(0)
        x = torch.cat([self.public(public).unsqueeze(1), seats, cards], 1)
        return self.head(self.norm(self.encoder(x)[:, 0]))
