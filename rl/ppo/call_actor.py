"""The Tichu call actor: a Bernoulli policy whose logit is the heuristic's margin plus a learned correction.

``logit = margin_weight * margin + residual(call features)``, where ``margin`` is ``tichuStrength`` minus the
threshold the heuristic calls at (Dart ``DefaultTichuCallStrategy.tichuMargin``) and the call features are the
state features and the cards received at the schupf (Dart ``callFeatures``). The residual's last layer starts at
zero, so a new actor calls as the heuristic does (Dart ``TichuCallActor``, ``PolicyTichuCallStrategy``).
"""

from __future__ import annotations

from typing import TYPE_CHECKING, cast, override

import torch
from safetensors import safe_open
from torch import nn
from torch.nn import functional

from rl.common.qnet import QNetwork, export_safetensors, layer_sizes, load_mlp
from rl.ppo.ppo_data import CALL_FEATURE_COUNT
from rl.schema import ACTION_OFFSET

if TYPE_CHECKING:
    from pathlib import Path

    from rl.ppo.ppo_data import PpoRows

MARGIN_WEIGHT_KEY = "margin_weight"  # stored as builder.margin_weight (Dart TichuCallActor.marginWeightKey)
MARGIN_WEIGHT = 5.0  # logit per point of margin: the heuristic's threshold, softened over about 0.2 strength
HIDDEN = [128, 64]


class CallActor(nn.Module):
    """``margin_weight * margin + residual(x)``; ``margin_weight`` learns too."""

    def __init__(self, residual: QNetwork, margin_weight: float) -> None:
        """Wrap ``residual`` (input: the call features) and the margin's weight."""
        super().__init__()
        self.residual = residual
        self.margin_weight = nn.Parameter(torch.tensor(float(margin_weight)))

    @classmethod
    def fresh(cls, margin_weight: float = MARGIN_WEIGHT) -> CallActor:
        """Return an actor that calls as the heuristic: the residual's last layer is zero."""
        residual = QNetwork(CALL_FEATURE_COUNT, HIDDEN)
        last = [m for m in residual.net if isinstance(m, nn.Linear)][-1]
        with torch.no_grad():
            last.weight.zero_()
            last.bias.zero_()
        return cls(residual, margin_weight)

    @override
    def forward(self, x: torch.Tensor, margin: torch.Tensor) -> torch.Tensor:
        """Return the logits of calling for call features ``x`` and heuristic margins ``margin``."""
        return self.margin_weight * margin + cast("torch.Tensor", self.residual(x)).squeeze(-1)


def call_inputs(rows: PpoRows, calls: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the call features and margins of ``calls`` (positions in ``rows.call_rows``)."""
    decisions = rows.call_rows[calls]
    x = torch.cat([rows.s[decisions, :ACTION_OFFSET].float(), rows.received[calls].float()], 1)
    return x, rows.margin[calls]


def call_log_probs(actor: CallActor, rows: PpoRows, calls: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the log-probability of each call decision's answer and each decision's entropy."""
    logit = actor(*call_inputs(rows, calls))
    called = rows.chosen[rows.call_rows[calls]] == 1
    logp = functional.logsigmoid(torch.where(called, logit, -logit))
    p = torch.sigmoid(logit)
    entropy = functional.binary_cross_entropy_with_logits(logit, p.detach(), reduction="none")
    return logp, entropy


def save_call_actor(actor: CallActor, path: Path) -> None:
    """Write ``actor`` for Dart (``TichuCallActor.fromBytes``)."""
    export_safetensors(
        actor.residual,
        path,
        metadata={"kind": "tichu_call_actor", MARGIN_WEIGHT_KEY: str(float(actor.margin_weight.detach()))},
    )


def load_call_actor(path: Path) -> CallActor:
    """Read an actor :func:`save_call_actor` wrote."""
    with safe_open(str(path), "pt") as f:
        meta = f.metadata() or {}
    weight = meta.get(f"builder.{MARGIN_WEIGHT_KEY}")
    if weight is None:
        msg = f"{path}: not a call actor (no builder.{MARGIN_WEIGHT_KEY})"
        raise SystemExit(msg)
    residual = load_mlp(path)
    if layer_sizes(residual)[0] != CALL_FEATURE_COUNT:
        msg = f"{path}: a call actor reads {CALL_FEATURE_COUNT} features"
        raise SystemExit(msg)
    return CallActor(residual, float(weight))
