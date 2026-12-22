"""Card-set transformer for the value net (``value_train.py --arch transformer``; Python only, not in Dart).

Tokens, each a ``dim``-vector:

- a card token per card still in a hand (``hands_only``; else all 56, played
  ones included): a learned embedding per card (rank and suit) plus one per
  location: my hand, left, partner, right (true holders), or played. Rows
  with fewer cards are padded and masked.
  With ``rank_tokens`` instead one token per rank (13) plus one for the 4
  special cards: the location of each of its 4 cards (4 x 5 one-hot)
  projected, plus a learned rank embedding. The same information in 19
  tokens instead of up to 61, so a step costs about a third.
- 4 seat tokens (me, left, partner, right): the hand's structure
  (``value_inputs.hand_structure``, 28) projected, plus a seat embedding;
  with ``plays`` also how fast it goes out and what it controls
  (``value_inputs.plays``, row column ``m``).
- 1 public token: trick, seats, self, the settlement
  (``value_inputs.settlement``) and, with ``context``, the endgame context
  (``value_inputs.endgame_context``) projected. Its output feeds the head.

With ``fate``, each card token also predicts whether the player's team
scores that card (an auxiliary target, like KataGo's ownership head): the
outputs gain 56 logits, one per card slot (0 for cards without a token;
with ``rank_tokens``, each rank token predicts its 4 cards).

Attention lets every card relate to every other (what beats what, who holds
the stoppers) with weights shared over cards and seats, where a flat MLP
learns each relation per card and seat.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import cast, override

import torch
from torch import nn
from torch.nn import functional

from rl.value import value_inputs as vi

CARDS = 56
LOCATIONS = 5  # mine, left, partner, right, played (absent cards: played)
STRUCTURE = 28
RANKS = 13
SUITS = 4
SPECIALS = 4
PUBLIC = (vi.TRICK.stop - vi.TRICK.start) + (vi.SEATS.stop - vi.SEATS.start) + (vi.SELF.stop - vi.SELF.start) + 19


def tokens(
    s: torch.Tensor, h: torch.Tensor, *, context: bool = False
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return (card locations (N, 56) long, seat structure (N, 4, 28), public (N, PUBLIC)) of a batch."""
    onehot = functional.one_hot(h.long().clamp_min(0), 3).float() * (h >= 0).unsqueeze(-1).float()
    hands = [s[:, vi.HAND], *(onehot[:, :, k] for k in range(3))]
    loc = torch.full(h.shape, 4, dtype=torch.long, device=h.device)
    for k, hand in enumerate(hands):
        loc = torch.where(hand > 0, k, loc)
    structure = vi.hand_structures(hands)
    public = [s[:, vi.TRICK], s[:, vi.SEATS], s[:, vi.SELF], vi.settlement(s, hands)]
    if context:
        public.append(vi.endgame_context(s))
    return loc, structure, torch.cat(public, 1)


def encode(
    encoder: nn.TransformerEncoder, x: torch.Tensor, pad: torch.Tensor | None, outputs: int | None = None
) -> torch.Tensor:
    """Run the pre-norm layers of ``encoder`` on tokens ``x`` with plain ops: faster (``pad``: masked out).

    With ``outputs`` the last layer updates, and the result holds, only that many first tokens.
    """
    n, length, dim = x.shape
    bias = None
    if pad is not None:
        bias = torch.zeros(n, 1, 1, length, dtype=x.dtype, device=x.device)
        bias = bias.masked_fill(pad[:, None, None, :], float("-inf"))
    for i, layer in enumerate(encoder.layers):
        attention = layer.self_attn
        heads = attention.num_heads
        qkv = functional.linear(layer.norm1(x), attention.in_proj_weight, attention.in_proj_bias)
        q, k, v = qkv.view(n, length, 3, heads, dim // heads).permute(2, 0, 3, 1, 4)
        if outputs is not None and i == len(encoder.layers) - 1:
            q, x = q[:, :, :outputs], x[:, :outputs]
        if bias is None:
            y = functional.scaled_dot_product_attention(q, k, v)
        else:
            # With a mask on the CPU plain products train twice as fast in bf16, if the weights stay in it.
            scores = q @ k.transpose(-1, -2) / (dim // heads) ** 0.5
            with torch.autocast(x.device.type, enabled=False):
                y = torch.softmax(scores + bias.to(scores.dtype), -1) @ v
        # New tensors, not in place: autograd keeps x for the layer norms.
        attended = x + attention.out_proj(y.transpose(1, 2).reshape(x.shape))
        x = cast("torch.Tensor", attended + layer.linear2(functional.relu(layer.linear1(layer.norm2(attended)))))
    return x


@dataclass(frozen=True)
class Layout:
    """Which tokens and outputs a :class:`CardTransformer` has (see the module docstring)."""

    hands_only: bool = False
    context: bool = False
    plays: bool = False
    fate: bool = False
    rank_tokens: bool = False


class CardTransformer(nn.Module):
    """Transformer encoder over card, seat and public tokens; ``outputs`` from the public token."""

    def __init__(
        self, outputs: int, layout: Layout = Layout(), dim: int = 128, layers: int = 4, heads: int = 4
    ) -> None:
        """Build the embeddings, the encoder and the head."""
        super().__init__()
        self.layout = layout
        if layout.rank_tokens:
            self.rank = nn.Embedding(RANKS + 1, dim)
            self.holders = nn.Linear(SUITS * LOCATIONS, dim)
        else:
            self.card = nn.Embedding(CARDS, dim)
            self.location = nn.Embedding(LOCATIONS, dim)
        self.seat = nn.Embedding(4, dim)
        self.structure = nn.Linear(STRUCTURE, dim)
        self.public = nn.Linear(PUBLIC + (vi.CONTEXT if layout.context else 0), dim)
        layer = nn.TransformerEncoderLayer(dim, heads, 2 * dim, dropout=0.0, batch_first=True, norm_first=True)
        self.encoder = nn.TransformerEncoder(layer, layers)
        self.norm = nn.LayerNorm(dim)
        self.head = nn.Sequential(nn.Linear(dim, dim), nn.ReLU(), nn.Linear(dim, outputs))
        # Zero-initialised: a net started from one without them computes the same at first.
        self.plays = nn.Linear(vi.PLAYS, dim) if layout.plays else None
        if self.plays is not None:
            nn.init.zeros_(self.plays.weight)
            nn.init.zeros_(self.plays.bias)
        self.fate = nn.Linear(dim, SUITS if layout.rank_tokens else 1) if layout.fate else None

    @override
    def forward(self, s: torch.Tensor, h: torch.Tensor, m: torch.Tensor | None = None) -> torch.Tensor:
        """Return the head's outputs (then 56 fate logits) for state features ``s``, holders ``h``, plays ``m``."""
        loc, structure, public = tokens(s, h, context=self.layout.context)
        seats = self.structure(structure) + self.seat.weight.unsqueeze(0) + self._plays(s, h, m)
        lead = torch.cat([self.public(public).unsqueeze(1), seats], 1)
        if self.layout.rank_tokens:
            return self._ranked(lead, loc)
        return self._carded(lead, loc)

    def _plays(self, s: torch.Tensor, h: torch.Tensor, m: torch.Tensor | None) -> torch.Tensor:
        """Return the seat tokens' plays term (``plays``; else 0)."""
        if self.plays is None:
            return torch.zeros((), device=s.device)
        if m is None:
            msg = "this transformer needs the rows' m column"
            raise ValueError(msg)
        onehot = functional.one_hot(h.long().clamp_min(0), 3).float() * (h >= 0).unsqueeze(-1).float()
        hands = [s[:, vi.HAND], *(onehot[:, :, k] for k in range(3))]
        return cast("torch.Tensor", self.plays(vi.plays(hands, m)))

    def _carded(self, lead: torch.Tensor, loc: torch.Tensor) -> torch.Tensor:
        """Run the card-token layout: a token per card (per card still in a hand with ``hands_only``)."""
        n = len(loc)
        if self.layout.hands_only:
            held = loc < LOCATIONS - 1
            k = max(1, int(held.sum(1).max()))
            order = torch.argsort(held.to(torch.int8), dim=1, descending=True, stable=True)[:, :k]
            cards = self.card(order) + self.location(loc.gather(1, order))
            pad = ~held.gather(1, order)
        else:
            order = torch.arange(CARDS, device=loc.device).unsqueeze(0).expand(n, -1)
            cards = self.card.weight.unsqueeze(0).expand(n, -1, -1) + self.location(loc)
            pad = torch.zeros(n, CARDS, dtype=torch.bool, device=loc.device)
        mask = torch.cat([torch.zeros(n, lead.shape[1], dtype=torch.bool, device=loc.device), pad], 1)
        y = self.norm(encode(self.encoder, torch.cat([lead, cards], 1), mask))
        out = cast("torch.Tensor", self.head(y[:, 0]))
        if self.fate is None:
            return out
        logits = self.fate(y[:, lead.shape[1] :])[:, :, 0].masked_fill(pad, 0.0)
        fate = torch.zeros(n, CARDS, device=loc.device).scatter(1, order, logits)
        return torch.cat([out, fate], 1)

    def _ranked(self, lead: torch.Tensor, loc: torch.Tensor) -> torch.Tensor:
        """Run the rank-token layout: 13 rank tokens and 1 special-card token."""
        n = len(loc)
        y = self.ranked_states(lead, functional.one_hot(loc, LOCATIONS).float())
        out = cast("torch.Tensor", self.head(y[:, 0]))
        if self.fate is None:
            return out
        logits = self.fate(y[:, lead.shape[1] :])
        suited = logits[:, :RANKS].transpose(1, 2).reshape(n, SUITS * RANKS)
        fate = torch.cat([suited, logits[:, RANKS]], 1).masked_fill(loc == LOCATIONS - 1, 0.0)
        return torch.cat([out, fate], 1)

    def ranked_states(self, lead: torch.Tensor, where: torch.Tensor) -> torch.Tensor:
        """Return the normed outputs of every token (N, 5 + 14, dim) of the rank-token layout.

        ``lead`` the public and seat tokens (N, 5, dim); ``where`` each card's location (N, 56, 5), one-hot or (a
        play net's beliefs about hidden cards) probabilities.
        """
        n = len(where)
        suited = where[:, : SUITS * RANKS].view(n, SUITS, RANKS, LOCATIONS).transpose(1, 2).reshape(n, RANKS, -1)
        holders = torch.cat([suited, where[:, SUITS * RANKS :].reshape(n, 1, -1)], 1)
        ranks = self.holders(holders) + self.rank.weight.unsqueeze(0)
        return cast("torch.Tensor", self.norm(encode(self.encoder, torch.cat([lead, ranks], 1), None)))
