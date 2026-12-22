"""Belief transformer: who holds each unseen card, from the state features and the round's moves.

Tokens, each a ``dim``-vector:

- 1 state token and 14 card tokens (one per rank, one for the 4 special cards), all from the state features by
  one linear layer.
- a token per move of the round (Dart ``encodeMoves``: columns ``q`` and ``t``): the sum of a learned vector for
  each of its fields, each card it played and how many moves ago it was.

Each card token gives its 4 cards' holder logits, the state token the structure heads: the outputs of the MLP
belief net, in its order.
"""

from __future__ import annotations

from typing import TYPE_CHECKING, override

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file
from torch import nn
from torch.nn import functional

from rl.common.qnet import QNetwork, export_safetensors, load_mlp
from rl.schema import STATE_FEATURE_COUNT
from rl.value.value_transformer import CARDS, RANKS, SPECIALS, SUITS, encode

if TYPE_CHECKING:
    from pathlib import Path

HOLDERS = 3
STATE_TOKENS = 1 + RANKS + 1
FIELD_SIZES = (4, 10, 27, 15, 5, 15, 15)  # Dart moveFieldSizes
MOVES = 128  # Dart moveLimit
MOVE_INPUTS = sum(FIELD_SIZES) + CARDS + MOVES  # rows of the move table: fields, cards, moves ago
# Batches run in parts of similar length, so that a long round does not pad the others.
PARTS = 8


class BeliefTransformer(nn.Module):
    """Transformer encoder over state, card and move tokens."""

    def __init__(self, structure: int, dim: int = 128, layers: int = 4, heads: int = 4) -> None:
        """Build the embeddings, the encoder and the heads (``structure`` outputs after the marginals)."""
        super().__init__()
        self.state = nn.Linear(STATE_FEATURE_COUNT, STATE_TOKENS * dim)
        self.moves = nn.Embedding(MOVE_INPUTS, dim)
        nn.init.normal_(self.moves.weight, std=0.3)
        layer = nn.TransformerEncoderLayer(dim, heads, 2 * dim, dropout=0.0, batch_first=True, norm_first=True)
        self.encoder = nn.TransformerEncoder(layer, layers, enable_nested_tensor=False)
        self.norm = nn.LayerNorm(dim)
        self.holders = nn.Linear(dim, SUITS * HOLDERS)
        self.structure = nn.Linear(dim, structure)

    def move_tokens(self, t: torch.Tensor, q: torch.Tensor) -> torch.Tensor:
        """Return the (N, L, dim) tokens of moves ``q`` (N, L, fields), whose cards ``t`` (N, 56) names."""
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
        length = (q[:, :, 0] >= 0).sum(1)
        order = torch.argsort(length)
        parts = [self._part(s[i], t[i], q[i, : max(1, int(length[i[-1]]))]) for i in order.chunk(PARTS)]
        return torch.cat(parts)[torch.argsort(order)]

    def _part(self, s: torch.Tensor, t: torch.Tensor, q: torch.Tensor) -> torch.Tensor:
        n = len(s)
        fixed = self.state(s).view(n, STATE_TOKENS, -1)
        x = torch.cat([fixed, self.move_tokens(t, q)], 1)
        pad = torch.cat([torch.zeros(n, STATE_TOKENS, dtype=torch.bool, device=s.device), q[:, :, 0] < 0], 1)
        y = self.norm(encode(self.encoder, x, pad, STATE_TOKENS))
        logits = self.holders(y[:, 1:])
        suited = logits[:, :RANKS].view(n, RANKS, SUITS, HOLDERS).transpose(1, 2).reshape(n, -1)
        special = logits[:, RANKS].view(n, SPECIALS * HOLDERS)
        return torch.cat([suited, special, self.structure(y[:, 0])], 1).float()


KIND = "belief_transformer"


def export_belief(net: nn.Module, path: Path, metadata: dict[str, object]) -> None:
    """Write a belief net for Dart ``BeliefModel``: an MLP or a transformer."""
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
    save_file({k: v.detach().float().cpu().contiguous() for k, v in net.state_dict().items()}, str(path), metadata=meta)


def load_belief(path: Path) -> QNetwork | BeliefTransformer:
    """Load a net written by :func:`export_belief`, on the CPU."""
    with safe_open(str(path), framework="pt", device="cpu") as reader:
        meta = dict(reader.metadata() or {})
    if meta.get("kind") != KIND:
        return load_mlp(path).eval()
    net = BeliefTransformer(int(meta["structure"]), int(meta["dim"]), int(meta["layers"]), int(meta["heads"]))
    net.load_state_dict(load_file(str(path)))
    return net.eval()
