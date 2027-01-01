"""The PPO critic: the rank-token value transformer, which sees every hand.

The net predicts how the round ends (outcome class: double victories, who goes out first and last) and the
card-point difference per class, calls left out. The value of a decision adds the calls' bonuses from who goes
out first, as Dart's ``MatchChance.expectedLead`` (``lib/agents/match_chance.dart``) does for the search's leaves.
"""

from __future__ import annotations

import json
from typing import TYPE_CHECKING, cast

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file
from torch.nn import functional

from rl.value import value_inputs
from rl.value.value_train import CLASSES, DOUBLE, DOUBLES, outcome_class
from rl.value.value_transformer import CardTransformer, Layout

if TYPE_CHECKING:
    from pathlib import Path

    from rl.ppo.ppo_data import PpoRows

BONUS = torch.tensor([0.0, 100.0, 200.0])  # no call, Tichu, Grand Tichu
SIDE = torch.tensor([1.0, -1.0, 1.0, -1.0])  # self, left, partner, right: our team or theirs
CHUNK = 8192  # decisions per batch on a GPU
CPU_CHUNK = 256  # on the CPU, where larger batches leave its cache: faster, the same values


def load_critic(path: Path) -> tuple[CardTransformer, float]:
    """Load a value transformer exported for Dart (``value_export.py``) and its scale (points per output unit)."""
    with safe_open(str(path), "pt") as f:
        meta = f.metadata() or {}
    if meta.get("kind") != "value_transformer" or meta.get("head") != "factored":
        msg = f"{path}: the critic must be a value transformer with the factored head, got {meta}"
        raise SystemExit(msg)
    layout = Layout(hands_only=True, context=json.loads(meta["context"]), rank_tokens=True)
    net = CardTransformer(
        2 * CLASSES, layout, dim=int(meta["dim"]), layers=int(meta["layers"]), heads=int(meta["heads"])
    )
    net.load_state_dict(load_file(str(path)))
    return net, float(meta["scale"])


def save_critic(net: CardTransformer, scale: float, path: Path) -> None:
    """Write the critic as ``value_export.py`` does, so Dart's search can use it as its leaf."""
    first = net.encoder.layers[0]
    meta = {
        "kind": "value_transformer",
        "tokens": "rank",
        "context": json.dumps(net.layout.context),
        "dim": str(first.self_attn.embed_dim),
        "heads": str(first.self_attn.num_heads),
        "layers": str(len(net.encoder.layers)),
        "head": "factored",
        "scale": str(scale),
    }
    tmp = path.with_name(path.name + ".tmp")
    save_file({k: v.detach().float().contiguous() for k, v in net.state_dict().items()}, str(tmp), metadata=meta)
    tmp.replace(path)


def first_out(p: torch.Tensor) -> torch.Tensor:
    """P(relative seat goes out first) from the class probabilities, as Dart's ``RoundOutcome.firstOut``.

    A double victory's first out is split between the two partners in proportion to their chances in the other
    outcomes (evenly when those are zero).
    """
    first = p[:, DOUBLES:].reshape(-1, 4, 4).sum(2)
    out = first.clone()
    for cls, (a, b) in enumerate(((0, 2), (1, 3))):
        total = first[:, a] + first[:, b]
        share = torch.where(total > 0, first[:, a] / total.clamp_min(1e-12), torch.full_like(total, 0.5))
        out[:, a] += p[:, cls] * share
        out[:, b] += p[:, cls] * (1 - share)
    return out


def round_value(out: torch.Tensor, scale: float, calls: torch.Tensor, first_now: torch.Tensor) -> torch.Tensor:
    """Return the expected us-minus-them round points, the calls included, of the net's raw outputs (points)."""
    p = functional.softmax(out[:, :CLASSES], 1)
    g = out[:, CLASSES : 2 * CLASSES] * scale
    g = torch.cat([torch.full_like(g[:, :1], DOUBLE), torch.full_like(g[:, :1], -DOUBLE), g[:, DOUBLES:]], 1)
    diff = (p * g).sum(1)
    first = first_out(p)
    known = first_now >= 0
    if bool(known.any()):
        first[known] = functional.one_hot(first_now[known], 4).to(first.dtype)
    bonus = BONUS.to(out.device)[calls]
    return diff + (bonus * (2 * first - 1) * SIDE.to(out.device)).sum(1)


def critic_inputs(rows: PpoRows, idx: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the critic's state features (up to the self block) and holders of decisions ``idx``."""
    return rows.s[idx, : value_inputs.SELF.stop].float(), rows.h[idx]


def _cpu_runs_bf16() -> bool:
    """Whether this CPU has bf16 products: without them bf16 takes twice as long as float32."""
    has = torch.cpu.get_capabilities()
    return bool(has.get("amx_bf16") or has.get("avx512_bf16"))


@torch.no_grad()
def outputs(net: CardTransformer, rows: PpoRows, wanted: torch.Tensor | None = None) -> torch.Tensor:
    """Return the net's raw outputs of every decision, or of those ``wanted`` alone (zeros for the others).

    On a CPU with bf16 products they run in bf16: a third faster, about 0.8 points RMS.
    """
    net.eval()
    cpu = rows.s.device.type == "cpu"
    bf16 = cpu and _cpu_runs_bf16()
    every = torch.arange(rows.decisions, device=rows.s.device) if wanted is None else wanted
    out = torch.zeros(rows.decisions, 2 * CLASSES, device=rows.s.device)
    chunk = CPU_CHUNK if cpu else CHUNK
    for i in range(0, every.numel(), chunk):
        idx = every[i : i + chunk]
        s, h = critic_inputs(rows, idx)
        with torch.autocast(rows.s.device.type, torch.bfloat16, enabled=bf16):
            out[idx] = cast("torch.Tensor", net(s, h)).float()
    return out


def values(net: CardTransformer, scale: float, rows: PpoRows, wanted: torch.Tensor | None = None) -> torch.Tensor:
    """Return the value (points, calls included) of every decision (``wanted``: as in :func:`outputs`)."""
    return round_value(outputs(net, rows, wanted), scale, rows.calls, rows.first_now)


def critic_loss(net: CardTransformer, scale: float, rows: PpoRows, idx: torch.Tensor) -> torch.Tensor:
    """Outcome-class cross-entropy plus the card difference of the actual class (``value_train.py``'s loss)."""
    s, h = critic_inputs(rows, idx)
    out = cast("torch.Tensor", net(s, h))
    cls = outcome_class(rows.first[idx], rows.double[idx], rows.last[idx])
    g = out[:, CLASSES : 2 * CLASSES].gather(1, cls.unsqueeze(1))[:, 0]
    plain = cls >= DOUBLES  # double victories have a fixed value
    return functional.cross_entropy(out[:, :CLASSES], cls) + functional.mse_loss(g[plain], rows.v[idx][plain] / scale)
