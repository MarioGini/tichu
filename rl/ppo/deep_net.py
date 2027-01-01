"""The deep play net: a residual trunk that reads the decision once, then a small net that scores every action.

Beside the state features the trunk reads the last moves in order and the exact cards received and passed
(Dart ``roundInputs``). Two extra tasks, in the trainer only, make it keep what the play tells about the hidden
cards and about how the round will end: who holds each unseen card, and the outcome class (who goes out first and
last, double victories). With a ``base``, an older plain play net, every score is the base's plus the deep net's: a
deep net starts from the base's play and learns what to change (:meth:`DeepPlayNet.start_from`). Dart runs it as
``PlayTrunk`` and an ``Mlp`` that reads the trunk's outputs.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from typing import TYPE_CHECKING, cast, override

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file
from torch import nn
from torch.nn import functional

from rl.common.qnet import BELIEF_MARGINALS, QNetwork, gather_batch_indices, linear_layers, load_mlp, mlp_tensors
from rl.ppo.ppo_data import ROUND_INPUT_COUNT
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET
from rl.value.belief_train import nll
from rl.value.value_train import CLASSES, outcome_class

if TYPE_CHECKING:
    from pathlib import Path

    from rl.ppo.ppo_data import PpoRows

KIND = "deep_play"  # Dart PlayTrunk.kind
BASE = "base."  # prefix of the base's tensors (Dart PlayTrunk.basePrefix)
TASKS = "task."  # prefix of the tasks' tensors, which Dart does not read
POINTS = 100.0  # points per unit of the output (Dart target_std)


@dataclass(frozen=True)
class DeepShape:
    """Sizes: ``blocks`` residual blocks of ``dim`` -> ``hidden`` -> ``dim``, and the action scorer's layers."""

    dim: int = 512
    hidden: int = 512
    blocks: int = 4
    head: tuple[int, ...] = (256, 64)


class DeepPlayNet(nn.Module):
    """Scores every action of a decision (see the module)."""

    def __init__(self, shape: DeepShape, base: QNetwork | None = None) -> None:
        """Build a fresh net; every block starts as the identity."""
        super().__init__()
        self.shape = shape
        dim, hidden = shape.dim, shape.hidden
        self.state = nn.Linear(ACTION_OFFSET, dim)
        self.round = nn.EmbeddingBag(ROUND_INPUT_COUNT, dim, mode="sum")
        nn.init.normal_(self.round.weight, std=ACTION_OFFSET**-0.5)
        self.norms = nn.ModuleList(nn.LayerNorm(dim) for _ in range(shape.blocks + 1))
        self.ups = nn.ModuleList(nn.Linear(dim, hidden) for _ in range(shape.blocks))
        self.downs = nn.ModuleList(nn.Linear(hidden, dim) for _ in range(shape.blocks))
        for down in self.downs:
            nn.init.zeros_(cast("nn.Linear", down).weight)
        self.head = QNetwork(dim + ACTION_FEATURE_COUNT, list(shape.head))
        self.holders = nn.Linear(dim, BELIEF_MARGINALS)
        self.outcome = nn.Linear(dim, CLASSES)
        self.base = base

    def start_from(self, base: QNetwork) -> None:
        """Play exactly as ``base`` from now on: the deep net keeps what it knows, but adds nothing yet."""
        self.base = base
        last = linear_layers(self.head)[-1]
        nn.init.zeros_(last.weight)
        nn.init.zeros_(last.bias)

    def trunk(self, rows: PpoRows, idx: torch.Tensor) -> torch.Tensor:
        """Return the trunk's outputs for the decisions ``idx``."""
        on, _, offsets = gather_batch_indices(idx, rows.on_starts)
        return self.trunk_of(rows.s[idx].float(), rows.on[on].long(), offsets, bf16=rows.s.device.type == "cpu")

    def trunk_of(self, state: torch.Tensor, on: torch.Tensor, offsets: torch.Tensor, *, bf16: bool) -> torch.Tensor:
        """Return the trunk's outputs for state features and round inputs (``on``, each decision's from ``offsets``)."""
        h = self.state(state) + self.round(on, offsets)
        with torch.autocast("cpu", torch.bfloat16, enabled=bf16):
            for norm, up, down in zip(self.norms, self.ups, self.downs, strict=False):
                h = torch.add(h, down(functional.relu(up(norm(h)))))  # not in place: the norm's gradient needs h
        return cast("torch.Tensor", self.norms[-1](h.float()))

    def scores(self, trunk: torch.Tensor, actions: torch.Tensor, group: torch.Tensor) -> torch.Tensor:
        """Return the deep net's own score (no base) of each of ``actions`` (``group``: its decision in ``trunk``)."""
        first, *rest = linear_layers(self.head)
        of_state, of_action = first.weight.split([self.shape.dim, ACTION_FEATURE_COUNT], 1)
        x = functional.linear(trunk, of_state, first.bias)[group] + functional.linear(actions, of_action)
        for layer in rest:
            x = layer(functional.relu(x))
        return cast("torch.Tensor", x).squeeze(-1)

    def task_losses(self, trunk: torch.Tensor, rows: PpoRows, idx: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        """Return the mean loss per unseen card of guessing its holder, and that of the outcome class."""
        total, cards = nll(self.holders(trunk), rows.h[idx])
        ended = outcome_class(rows.first[idx], rows.double[idx], rows.last[idx])
        return total / max(cards, 1), functional.cross_entropy(self.outcome(trunk), ended)

    @override
    def forward(self, rows: PpoRows, idx: torch.Tensor) -> torch.Tensor:
        """Return the score of every action of the decisions ``idx`` (in the order of ``gather_batch_indices``)."""
        return self.scores_of(self.trunk(rows, idx), rows, idx)

    def scores_of(self, trunk: torch.Tensor, rows: PpoRows, idx: torch.Tensor) -> torch.Tensor:
        """Return :meth:`forward` from the trunk's outputs for ``idx``."""
        act, group, _ = gather_batch_indices(idx, rows.starts)
        actions = rows.a[act].float()
        scores = self.scores(trunk, actions, group)
        if self.base is None:
            return scores
        first, *rest = linear_layers(self.base)
        of_state, of_action = first.weight.split([ACTION_OFFSET, ACTION_FEATURE_COUNT], 1)
        x = functional.linear(rows.s[idx].float(), of_state, first.bias)[group] + functional.linear(actions, of_action)
        for layer in rest:
            x = layer(functional.relu(x))
        return scores + cast("torch.Tensor", x).squeeze(-1)


def save_deep_net(net: DeepPlayNet, path: Path) -> None:
    """Write ``net`` for Dart (``LoadedNet``) and :func:`load_deep_net`."""
    tensors, meta = mlp_tensors(net.head)
    shape = net.shape
    meta |= {
        "target_mean": "0.0",
        "target_std": str(POINTS),
        "builder.kind": KIND,
        "builder.inputs": str(ACTION_OFFSET + ROUND_INPUT_COUNT),
        "builder.dim": str(shape.dim),
        "builder.hidden": str(shape.hidden),
        "builder.blocks": str(shape.blocks),
    }
    tensors["trunk.input.weight"] = torch.cat([net.state.weight, net.round.weight.T], 1)
    tensors["trunk.input.bias"] = net.state.bias
    for part in ("norms", "ups", "downs"):
        for name, value in getattr(net, part).state_dict().items():
            tensors[f"trunk.{part}.{name}"] = value
    for part in ("holders", "outcome"):
        for name, value in getattr(net, part).state_dict().items():
            tensors[f"{TASKS}{part}.{name}"] = value
    if net.base is not None:
        of_base, sizes = mlp_tensors(net.base, BASE)
        tensors |= of_base
        meta |= sizes
    path.parent.mkdir(parents=True, exist_ok=True)
    save_file({k: v.detach().float().cpu().contiguous() for k, v in tensors.items()}, str(path), metadata=meta)


def is_deep_net(path: Path) -> bool:
    """Return whether the play net file at ``path`` is a deep one."""
    with safe_open(str(path), "pt") as f:
        return bool((f.metadata() or {}).get("builder.kind") == KIND)


def load_deep_net(path: Path) -> DeepPlayNet:
    """Read a net :func:`save_deep_net` wrote, on the CPU (its tasks fresh when the file has none)."""
    with safe_open(str(path), "pt") as f:
        meta = f.metadata() or {}
    sizes = json.loads(meta["layer_sizes"])
    net = DeepPlayNet(
        DeepShape(
            int(meta["builder.dim"]), int(meta["builder.hidden"]), int(meta["builder.blocks"]), tuple(sizes[1:-1])
        ),
        load_mlp(path, BASE) if f"{BASE}layer_sizes" in meta else None,
    )
    tensors = {k: v.float() for k, v in load_file(str(path)).items()}
    weight = tensors["trunk.input.weight"]
    state = net.state_dict()
    state["state.weight"], state["round.weight"] = weight[:, :ACTION_OFFSET], weight[:, ACTION_OFFSET:].T
    state["state.bias"] = tensors["trunk.input.bias"]
    for name in state:
        for prefix in ("trunk.", TASKS):
            if prefix + name in tensors:
                state[name] = tensors[prefix + name]
    net.load_state_dict(state)
    with torch.no_grad():
        for i, layer in enumerate(linear_layers(net.head)):
            layer.weight.copy_(tensors[f"layer.{i}.weight"])
            layer.bias.copy_(tensors[f"layer.{i}.bias"])
    return net
