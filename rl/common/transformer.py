"""Shared by the value and the belief transformer: the card slots and a fast encoder pass."""

from __future__ import annotations

from typing import cast

import torch
from torch import nn
from torch.nn import functional

# Card slots: suit * RANKS + rank for the suited cards, then the specials.
CARDS = 56
RANKS = 13
SUITS = 4
SPECIALS = 4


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
