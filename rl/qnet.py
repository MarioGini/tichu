"""The MLP of all nets: model, loading and safetensors export (Dart ``Mlp``)."""

from __future__ import annotations

import json
import os
from typing import TYPE_CHECKING, Protocol, cast, override

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file
from torch import nn

from schema import TOTAL_FEATURE_COUNT

if TYPE_CHECKING:
    from pathlib import Path

# Input and output size at least.
_MIN_LAYER_SIZES = 2


class HasNet(Protocol):
    """A model whose exported layers are ``net``."""

    net: nn.Sequential


class QNetwork(nn.Module):
    """ReLU MLP (Dart ``Mlp``)."""

    def __init__(self, input_dim: int, hidden_sizes: list[int], outputs: int = 1) -> None:
        """Build input -> hidden ReLU layers -> outputs."""
        super().__init__()
        layers: list[nn.Module] = []
        prev = input_dim
        for h in hidden_sizes:
            layers += [nn.Linear(prev, h), nn.ReLU()]
            prev = h
        layers.append(nn.Linear(prev, outputs))
        self.net = nn.Sequential(*layers)

    @override
    def forward(self, x: torch.Tensor) -> torch.Tensor:
        """Apply the MLP."""
        return cast("torch.Tensor", self.net(x))


def select_device() -> torch.device:
    """Return the GPU if there is one, else the CPU (``TICHU_TORCH_THREADS`` threads)."""
    if torch.cuda.is_available():
        return torch.device("cuda")
    torch.set_num_threads(int(os.environ.get("TICHU_TORCH_THREADS", "0")) or max(1, os.cpu_count() or 1))
    return torch.device("cpu")


def _linear(model: HasNet) -> list[nn.Linear]:
    return [m for m in model.net if isinstance(m, nn.Linear)]


def layer_sizes(model: HasNet) -> list[int]:
    """Return the input size, then each linear layer's output size."""
    linear = _linear(model)
    return [linear[0].in_features] + [m.out_features for m in linear]


def load_mlp(path: Path) -> QNetwork:
    """Load an MLP written by :func:`export_safetensors`, on the CPU."""
    with safe_open(str(path), framework="pt", device="cpu") as reader:
        sizes = json.loads(dict(reader.metadata() or {}).get("layer_sizes", "[]"))
    if len(sizes) < _MIN_LAYER_SIZES:
        msg = f"{path}: invalid layer_sizes={sizes}"
        raise ValueError(msg)
    model = QNetwork(sizes[0], sizes[1:-1], sizes[-1])
    tensors = load_file(str(path))
    for i, linear in enumerate(_linear(model)):
        w, b = tensors.get(f"layer.{i}.weight"), tensors.get(f"layer.{i}.bias")
        if w is None or b is None:
            msg = f"missing layer.{i}.* tensors in {path}"
            raise ValueError(msg)
        if w.shape != linear.weight.shape or b.shape != linear.bias.shape:
            msg = f"{path}: layer.{i} shape {tuple(w.shape)} != {tuple(linear.weight.shape)}"
            raise ValueError(msg)
        with torch.no_grad():
            linear.weight.copy_(w.to(linear.weight.dtype))
            linear.bias.copy_(b.to(linear.bias.dtype))
    return model


def load_qnetwork_from_safetensors(path: Path, device: torch.device, *, belief_inputs: int = 0) -> QNetwork:
    """Load a play net (optionally with ``belief_inputs`` after the state)."""
    model = load_mlp(path)
    sizes = layer_sizes(model)
    if sizes[0] not in {TOTAL_FEATURE_COUNT, TOTAL_FEATURE_COUNT + belief_inputs}:
        msg = f"{path}: input_dim={sizes[0]} != current TOTAL_FEATURE_COUNT={TOTAL_FEATURE_COUNT}"
        raise ValueError(msg)
    if sizes[-1] != 1:
        msg = f"{path}: output_dim={sizes[-1]} != 1"
        raise ValueError(msg)
    return model.to(device)


def gather_batch_indices(
    decision_idx: torch.Tensor,
    decision_starts: torch.Tensor,
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return the rows of a batch of decisions, each row's decision and each decision's first row."""
    starts = decision_starts[decision_idx]
    lengths = decision_starts[decision_idx + 1] - starts
    cum = torch.cumsum(lengths, dim=0)
    decision_offset = torch.cat([torch.zeros(1, dtype=torch.long, device=decision_idx.device), cum[:-1]])
    total = int(cum[-1].item()) if cum.numel() > 0 else 0
    row_to_local_decision = torch.repeat_interleave(
        torch.arange(decision_idx.numel(), device=decision_idx.device),
        lengths,
    )
    local = torch.arange(total, device=decision_idx.device) - decision_offset[row_to_local_decision]
    return starts[row_to_local_decision] + local, row_to_local_decision, decision_offset


def export_safetensors(
    model: HasNet,
    path: Path,
    *,
    target_mean: float = 0.0,
    target_std: float = 1.0,
    metadata: dict[str, object] | None = None,
) -> None:
    """Write ``model.net`` for Dart ``Mlp`` (outputs x ``target_std``); ``metadata`` goes to ``builder.*``."""
    tensors: dict[str, torch.Tensor] = {}
    for i, layer in enumerate(_linear(model)):
        tensors[f"layer.{i}.weight"] = layer.weight.detach().cpu().contiguous()
        tensors[f"layer.{i}.bias"] = layer.bias.detach().cpu().contiguous()
    meta = {
        "layer_sizes": json.dumps(layer_sizes(model)),
        "target_mean": str(target_mean),
        "target_std": str(target_std),
    }
    for k, v in (metadata or {}).items():
        meta[f"builder.{k}"] = v if isinstance(v, str) else json.dumps(v)
    path.parent.mkdir(parents=True, exist_ok=True)
    save_file(tensors, str(path), metadata=meta)
