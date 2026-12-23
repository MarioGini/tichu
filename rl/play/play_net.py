"""Shared by the play net's trainers (PPO and the clone): its suit augmentation and its export for Dart."""

from __future__ import annotations

from typing import TYPE_CHECKING

from rl.common.qnet import QNetwork, export_safetensors, layer_sizes
from rl.common.training import permute_suit_blocks, random_suit_perms
from rl.schema import SPEC

if TYPE_CHECKING:
    from pathlib import Path

    import torch

SCALE = 100.0  # points per unit of the net's output (its target_std)
SUITED_BLOCKS = (SPEC.group("hand").offset, SPEC.group("played").offset)


def permute_suits(s: torch.Tensor) -> torch.Tensor:
    """Relabel the suits of each decision's hand and played bitmaps at random."""
    return permute_suit_blocks(s, random_suit_perms(s.shape[0], s.device), SUITED_BLOCKS)


def export_play_net(model: QNetwork, path: Path, algorithm: str) -> None:
    """Write the play net for Dart (all at once: a stopped run keeps the old file)."""
    tmp = path.with_name(f"{path.name}.tmp")
    metadata: dict[str, object] = {"algorithm": algorithm, "architecture": layer_sizes(model)}
    export_safetensors(model, tmp, target_std=SCALE, metadata=metadata)
    tmp.replace(path)
