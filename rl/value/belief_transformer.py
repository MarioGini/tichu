"""Belief transformer: who holds each unseen card, from the state features and the round's moves.

Tokens, each a ``dim``-vector:

- 1 state token and 14 card tokens (one per rank, one for the 4 special cards), each its own reading of a
  ``SUMMARY``-wide linear summary of the state features (:data:`SUMMARY_INPUTS`: those that help). A card token
  adds what is known about its own cards (:func:`card_features` and who holds the cards I passed) by weights that
  all ranks share.
- a token per move of the round (Dart ``encodeMoves``: columns ``q`` and ``t``): the sum of a learned vector for
  each of its fields, each card it played and how many moves ago it was.

Each card token gives its 4 cards' holder logits, the state token the structure heads: the outputs of the MLP
belief net, in its order.
"""

from __future__ import annotations

from typing import TYPE_CHECKING, cast, override

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file
from torch import nn
from torch.nn import functional

from rl.common.qnet import QNetwork, export_safetensors, load_mlp
from rl.value import value_inputs as vi
from rl.value.value_transformer import CARDS, RANKS, SPECIALS, SUITS, encode

if TYPE_CHECKING:
    from pathlib import Path

HOLDERS = 3
STATE_TOKENS = 1 + RANKS + 1
SUMMARY = 64
# State features the net reads: cards, unseen; seats, scores; history; received, passed. Left out: the trick (the
# moves tell it), the shape of my hand, the claim analysis, the partner's signal and whose turn it is.
SUMMARY_INPUTS = [*range(129), *range(149, 191), *range(201, 267), *range(271, 373)]
# State features given once per rank (13, then the 4 specials): unseen; per other player played, received.
BY_RANK = (112, 201, 223, 245, 271, 288, 305)
KNOWN = SUITS * HOLDERS  # per card of a token who holds it, if I passed it (:func:`known_holders`)
RANK_FEATURES = 2 * SUITS + len(BY_RANK) + KNOWN
CARD_FEATURES = RANK_FEATURES + SPECIALS * (2 + len(BY_RANK)) + KNOWN
FIELD_SIZES = (4, 10, 27, 15, 5, 15, 15)  # Dart moveFieldSizes
MOVES = 128  # Dart moveLimit
MOVE_INPUTS = sum(FIELD_SIZES) + CARDS + MOVES  # rows of the move table: fields, cards, moves ago
# Batches run in parts of similar length, so that a long round does not pad the others.
PARTS = 8


def card_features() -> torch.Tensor:
    """Return the state feature behind each input of the 14 card tokens (14, CARD_FEATURES); -1: none.

    A rank fills the first RANK_FEATURES inputs (its 4 cards in my hand, played, then BY_RANK, then KNOWN), the
    specials the rest.
    """
    rows = torch.full((RANKS + 1, CARD_FEATURES), -1)
    for r in range(RANKS):
        cards = [start + suit * RANKS + r for start in (vi.HAND.start, vi.PLAYED.start) for suit in range(SUITS)]
        rows[r, : RANK_FEATURES - KNOWN] = torch.tensor(cards + [start + r for start in BY_RANK])
    first = [vi.HAND.start + SUITS * RANKS, vi.PLAYED.start + SUITS * RANKS, *(start + RANKS for start in BY_RANK)]
    rows[RANKS, RANK_FEATURES:-KNOWN] = torch.tensor([start + card for start in first for card in range(SPECIALS)])
    return rows


def known_holders(t: torch.Tensor) -> torch.Tensor:
    """Return who holds each card I passed that is still held (N, 56; -1: not such a card), from ``t`` below -1."""
    return torch.where(t < -1, -2 - t, -1)


class BeliefTransformer(nn.Module):
    """Transformer encoder over state, card and move tokens."""

    def __init__(self, structure: int, dim: int = 128, layers: int = 4, heads: int = 4) -> None:
        """Build the embeddings, the encoder and the heads (``structure`` outputs after the marginals)."""
        super().__init__()
        self.summary = nn.Linear(len(SUMMARY_INPUTS), SUMMARY, bias=False)
        self.state = nn.Linear(SUMMARY, STATE_TOKENS * dim)
        self.cards = nn.Linear(CARD_FEATURES, dim, bias=False)
        self.register_buffer("features", card_features(), persistent=False)
        self.moves = nn.Embedding(MOVE_INPUTS, dim)
        nn.init.normal_(self.moves.weight, std=0.3)
        layer = nn.TransformerEncoderLayer(dim, heads, 2 * dim, dropout=0.0, batch_first=True, norm_first=True)
        self.encoder = nn.TransformerEncoder(layer, layers, enable_nested_tensor=False)
        self.norm = nn.LayerNorm(dim)
        self.holders = nn.Linear(dim, SUITS * HOLDERS)
        self.structure = nn.Linear(dim, structure)

    def state_tokens(self, s: torch.Tensor, t: torch.Tensor) -> torch.Tensor:
        """Return the (N, STATE_TOKENS, dim) state and card tokens of state features ``s`` and cards ``t``."""
        tokens = self.state(self.summary(s[:, SUMMARY_INPUTS])).view(len(s), STATE_TOKENS, -1)
        features = self.get_buffer("features")
        own = s[:, features.clamp_min(0)] * (features >= 0)
        holder = known_holders(t.long())
        known = functional.one_hot(holder.clamp_min(0), HOLDERS) * (holder >= 0)[..., None]
        suited = known[:, : SUITS * RANKS].view(-1, SUITS, RANKS, HOLDERS).transpose(1, 2).flatten(2)
        own[:, :RANKS, RANK_FEATURES - KNOWN : RANK_FEATURES] = suited.to(own.dtype)
        own[:, RANKS, -KNOWN:] = known[:, SUITS * RANKS :].flatten(1).to(own.dtype)
        return torch.cat([tokens[:, :1], tokens[:, 1:] + self.cards(own)], 1)

    def move_tokens(self, t: torch.Tensor, q: torch.Tensor) -> torch.Tensor:
        """Return the (N, L, dim) tokens of moves ``q`` (N, L, fields), whose cards ``t`` (N, 56) names (from 0)."""
        held = q[:, :, 0] >= 0
        length = held.sum(1, keepdim=True)
        index = [q[:, :, i].long().clamp_min(0) + sum(FIELD_SIZES[:i]) for i in range(len(FIELD_SIZES))]
        at = torch.arange(q.shape[1], device=q.device)
        index.append(sum(FIELD_SIZES) + CARDS + (length - 1 - at).clamp_min(0))
        rows = torch.stack(index, 2).flatten(0, 1)
        x = functional.embedding_bag(rows, self.moves.weight, mode="sum").view(len(q), q.shape[1], -1)
        cards = self.moves.weight[sum(FIELD_SIZES) : sum(FIELD_SIZES) + CARDS] * (t >= 0).unsqueeze(-1)
        where = t.long().clamp_min(0).unsqueeze(-1).expand(-1, -1, x.shape[2])
        return x.scatter_add(1, where, cards)

    @override
    def forward(self, s: torch.Tensor, t: torch.Tensor, q: torch.Tensor) -> torch.Tensor:
        """Return the marginal logits (card slot x holder), then the structure logits."""
        return self.logits(self.tokens(s, t, q))

    def tokens(self, s: torch.Tensor, t: torch.Tensor, q: torch.Tensor) -> torch.Tensor:
        """Return the normed state and card tokens (N, STATE_TOKENS, dim) after the encoder."""
        length = (q[:, :, 0] >= 0).sum(1)
        order = torch.argsort(length)
        parts = [self._part(s[i], t[i], q[i, : max(1, int(length[i[-1]]))]) for i in order.chunk(PARTS)]
        return torch.cat(parts)[torch.argsort(order)]

    def _part(self, s: torch.Tensor, t: torch.Tensor, q: torch.Tensor) -> torch.Tensor:
        x = torch.cat([self.state_tokens(s, t), self.move_tokens(t, q)], 1)
        pad = torch.cat([torch.zeros(len(s), STATE_TOKENS, dtype=torch.bool, device=s.device), q[:, :, 0] < 0], 1)
        return cast("torch.Tensor", self.norm(encode(self.encoder, x, pad, STATE_TOKENS)))[:, :STATE_TOKENS]

    def logits(self, y: torch.Tensor) -> torch.Tensor:
        """Return the outputs of :meth:`forward` from the :meth:`tokens` ``y``."""
        n = len(y)
        logits = self.holders(y[:, 1:])
        suited = logits[:, :RANKS].view(n, RANKS, SUITS, HOLDERS).transpose(1, 2).reshape(n, -1)
        special = logits[:, RANKS].view(n, SPECIALS * HOLDERS)
        return torch.cat([suited, special, self.structure(y[:, 0])], 1).float()


KIND = "belief_transformer"
HANDS = "hands."  # the tensors of the hand head (hand_head.py) in the same file


def export_belief(net: nn.Module, path: Path, metadata: dict[str, object]) -> None:
    """Write a belief net for Dart ``BeliefModel``: an MLP, or a transformer in float16 (half the download)."""
    if isinstance(net, QNetwork):
        export_safetensors(net, path, metadata=metadata)
        return
    if not isinstance(net, BeliefTransformer):
        msg = f"not a belief net: {type(net).__name__}"
        raise TypeError(msg)
    attention = net.encoder.layers[0].self_attn
    meta = {
        "kind": KIND,
        "dim": str(attention.embed_dim),
        "heads": str(attention.num_heads),
        "layers": str(len(net.encoder.layers)),
        "structure": str(net.structure.out_features),
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    save_file({k: v.detach().half().cpu().contiguous() for k, v in net.state_dict().items()}, str(path), metadata=meta)


def load_belief(path: Path) -> QNetwork | BeliefTransformer:
    """Load a net written by :func:`export_belief`, on the CPU."""
    with safe_open(str(path), framework="pt", device="cpu") as reader:
        meta = dict(reader.metadata() or {})
    if meta.get("kind") != KIND:
        return load_mlp(path).eval()
    net = BeliefTransformer(int(meta["structure"]), int(meta["dim"]), int(meta["layers"]), int(meta["heads"]))
    net.load_state_dict({k: v for k, v in load_file(str(path)).items() if not k.startswith(HANDS)})
    return net.eval()
