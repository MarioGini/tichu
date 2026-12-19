"""The MLP of all nets: model, loading and safetensors export (Dart ``Mlp``)."""

from __future__ import annotations

import json
import os
from typing import TYPE_CHECKING, Protocol, cast, override

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file
from torch import nn

from rl.schema import STATE_FEATURE_COUNT, TOTAL_FEATURE_COUNT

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


def linear_layers(model: HasNet) -> list[nn.Linear]:
    """Return the model's linear layers in order."""
    return [m for m in model.net if isinstance(m, nn.Linear)]


def layer_sizes(model: HasNet) -> list[int]:
    """Return the input size, then each linear layer's output size."""
    linear = linear_layers(model)
    return [linear[0].in_features] + [m.out_features for m in linear]


# A play net that reads a belief net's outputs carries that net in its file,
# under this prefix (tensors ``belief.layer.*``, metadata ``belief.layer_sizes``).
BELIEF_PREFIX = "belief."
# A belief net's first outputs: card slot x (left, partner, right) logits.
BELIEF_MARGINALS = 56 * 3


def load_mlp(path: Path, prefix: str = "") -> QNetwork:
    """Load an MLP written by :func:`export_safetensors` (``prefix``: an embedded net, e.g. the belief), on the CPU."""
    with safe_open(str(path), framework="pt", device="cpu") as reader:
        sizes = json.loads(dict(reader.metadata() or {}).get(f"{prefix}layer_sizes", "[]"))
    if len(sizes) < _MIN_LAYER_SIZES:
        msg = f"{path}: invalid {prefix}layer_sizes={sizes}"
        raise ValueError(msg)
    model = QNetwork(sizes[0], sizes[1:-1], sizes[-1])
    tensors = load_file(str(path))
    for i, linear in enumerate(linear_layers(model)):
        name = f"{prefix}layer.{i}"
        w, b = tensors.get(f"{name}.weight"), tensors.get(f"{name}.bias")
        if w is None or b is None:
            msg = f"missing {name}.* tensors in {path}"
            raise ValueError(msg)
        if w.shape != linear.weight.shape or b.shape != linear.bias.shape:
            msg = f"{path}: {name} shape {tuple(w.shape)} != {tuple(linear.weight.shape)}"
            raise ValueError(msg)
        with torch.no_grad():
            linear.weight.copy_(w.to(linear.weight.dtype))
            linear.bias.copy_(b.to(linear.bias.dtype))
    return model


def load_belief_net(path: Path, *, carried: bool = False) -> QNetwork:
    """Load a belief net (``belief_train.py``), or with ``carried`` the one the play net at ``path`` carries.

    A belief net reads the state features and puts the 56 x 3 holder logits first (structure heads may follow).
    """
    net = load_mlp(path, BELIEF_PREFIX if carried else "")
    sizes = layer_sizes(net)
    if sizes[0] != STATE_FEATURE_COUNT or sizes[-1] < BELIEF_MARGINALS:
        msg = f"{path}: not a belief net (layer sizes {sizes})"
        raise ValueError(msg)
    return net.eval()


def carries_belief(path: Path) -> bool:
    """Return whether the net file at ``path`` carries a belief net (:data:`BELIEF_PREFIX`)."""
    with safe_open(str(path), framework="pt", device="cpu") as reader:
        return f"{BELIEF_PREFIX}layer_sizes" in dict(reader.metadata() or {})


def mlp_tensors(model: HasNet, prefix: str = "") -> tuple[dict[str, torch.Tensor], dict[str, str]]:
    """Return ``model``'s weights and its ``layer_sizes`` metadata, named with ``prefix``."""
    tensors: dict[str, torch.Tensor] = {}
    for i, layer in enumerate(linear_layers(model)):
        tensors[f"{prefix}layer.{i}.weight"] = layer.weight.detach().float().cpu().contiguous()
        tensors[f"{prefix}layer.{i}.bias"] = layer.bias.detach().float().cpu().contiguous()
    return tensors, {f"{prefix}layer_sizes": json.dumps(layer_sizes(model))}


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
    tensors, meta = mlp_tensors(model)
    meta |= {"target_mean": str(target_mean), "target_std": str(target_std)}
    for k, v in (metadata or {}).items():
        meta[f"builder.{k}"] = v if isinstance(v, str) else json.dumps(v)
    path.parent.mkdir(parents=True, exist_ok=True)
    save_file(tensors, str(path), metadata=meta)


def embed_belief(path: Path, belief: HasNet) -> None:
    """Add ``belief`` to the net file at ``path`` (under :data:`BELIEF_PREFIX`).

    A play net that reads a belief net's outputs carries that net, so it always runs with the belief it was
    trained with (Dart ``LoadedNet.belief``, ``PlayTransformer``).
    """
    with safe_open(str(path), framework="pt", device="cpu") as reader:
        meta = dict(reader.metadata() or {})
    tensors = load_file(str(path))
    bt, bm = mlp_tensors(belief, BELIEF_PREFIX)
    save_file(tensors | bt, str(path), metadata=meta | bm)
