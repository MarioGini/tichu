"""The schupf actor: a softmax over the sensible passes, starting from the rule's (Dart ``SchupfActor``).

``logit = logit_scale * net(schupf features) + rule_weight * (the rule's pass)``. The net starts as a schupf value
net (``tichu_schupf_v5``: points / 100), so the first passes it tries instead of the rule's are plausible ones.
"""

from __future__ import annotations

from typing import TYPE_CHECKING, cast, override

import torch
from safetensors import safe_open
from torch import nn

from rl.common.qnet import QNetwork, export_safetensors, gather_batch_indices, layer_sizes, load_mlp
from rl.schupf_calls.schupf_train import LEFT, PARTNER, RIGHT, SIZE

if TYPE_CHECKING:
    from pathlib import Path

    from rl.ppo.ppo_data import PpoRows

LOGIT_SCALE = 20.0  # per 100 points: a temperature of 5 points
RULE_WEIGHT = 8.0


class SchupfActor(nn.Module):
    """The pass policy; ``rule_weight`` learns too."""

    def __init__(self, net: QNetwork, logit_scale: float = LOGIT_SCALE, rule_weight: float = RULE_WEIGHT) -> None:
        """Wrap ``net`` (input: the schupf features)."""
        super().__init__()
        self.net = net
        self.logit_scale = logit_scale
        self.rule_weight = nn.Parameter(torch.tensor(float(rule_weight)))

    @override
    def forward(self, base: torch.Tensor, slots: torch.Tensor, group: torch.Tensor) -> torch.Tensor:
        """Return the logits (without the rule's weight) of the passes ``slots`` (left, partner, right).

        ``base``: each decision's hand and context features; ``group``: each pass's decision.
        """
        first = cast("nn.Linear", self.net.net[0])
        columns = first.weight.t()
        passed = [columns[offset + slots[:, i]] for i, offset in enumerate((LEFT, PARTNER, RIGHT))]
        x = first(base)[group] + passed[0] + passed[1] + passed[2]
        return self.logit_scale * cast("torch.Tensor", self.net.net[1:](x)).squeeze(-1)


def pass_log_probs(actor: SchupfActor, rows: PpoRows, passes: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the log-probability of each pass decision's choice and each decision's entropy.

    ``passes``: positions in ``rows.pass_rows``.
    """
    options, group, offset = gather_batch_indices(passes, rows.pass_starts)
    k = int(passes.numel())
    scores = cast("torch.Tensor", actor(rows.pass_base[passes].float(), rows.pass_slots[options].long(), group))
    rule = torch.zeros_like(scores)
    rule[offset + rows.pass_rule[passes]] = 1.0
    z = scores + actor.rule_weight * rule
    top = torch.full((k,), float("-inf"), device=z.device).scatter_reduce(0, group, z.detach(), reduce="amax")
    lse = torch.zeros(k, device=z.device).scatter_add(0, group, (z - top[group]).exp()).log() + top
    logp = z - lse[group]
    entropy = -torch.zeros(k, device=z.device).scatter_add(0, group, logp.exp() * logp)
    chosen = offset + rows.chosen[rows.pass_rows[passes]]
    return logp.index_select(0, chosen), entropy


def save_schupf_actor(actor: SchupfActor, path: Path) -> None:
    """Write ``actor`` for Dart (``SchupfActor.fromBytes``)."""
    export_safetensors(
        actor.net,
        path,
        metadata={
            "kind": "schupf_actor",
            "logit_scale": str(actor.logit_scale),
            "rule_weight": str(float(actor.rule_weight.detach())),
        },
    )


def load_schupf_actor(path: Path) -> SchupfActor:
    """Read a schupf actor, or start one from a schupf value net."""
    with safe_open(str(path), "pt") as f:
        meta = f.metadata() or {}
    net = load_mlp(path)
    if layer_sizes(net)[0] != SIZE:
        msg = f"{path}: a schupf actor reads {SIZE} features"
        raise SystemExit(msg)
    return SchupfActor(
        net,
        float(meta.get("builder.logit_scale", LOGIT_SCALE)),
        float(meta.get("builder.rule_weight", RULE_WEIGHT)),
    )
