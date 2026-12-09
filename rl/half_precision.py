#!/usr/bin/env python3
"""Store safetensors nets as float16 for the app: half the download, the same bots.

The app's nets are downloaded by every visitor of the web app, uncompressed (float data hardly
compresses), so the shipped ones are float16. The Dart parser (``lib/agents/nn/safetensors.dart``)
reads float16 and float32 alike into float64; training writes float32, and loaders here
(``qnet.load_mlp``) cast to the model's dtype. Rewrites each file in place (metadata kept) and
prints the largest rounding error; refuses a weight outside float16's finite range.

  rl/.venv/bin/python rl/half_precision.py assets/bots/*.safetensors
"""

from __future__ import annotations

import argparse
from pathlib import Path

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file


def to_half(path: Path) -> float:
    """Rewrite ``path`` with its float32 tensors as float16; return the largest absolute rounding error."""
    with safe_open(str(path), framework="pt", device="cpu") as reader:
        metadata = dict(reader.metadata() or {})
    tensors = load_file(str(path))
    worst = 0.0
    halves: dict[str, torch.Tensor] = {}
    for name, tensor in tensors.items():
        if tensor.dtype == torch.float16:
            halves[name] = tensor
            continue
        if tensor.dtype != torch.float32:
            msg = f"{path}: {name} is {tensor.dtype}, expected float32 or float16"
            raise SystemExit(msg)
        half = tensor.half()
        if not torch.isfinite(half).all():
            msg = f"{path}: {name} has weights outside float16's range"
            raise SystemExit(msg)
        worst = max(worst, (half.float() - tensor).abs().max().item())
        halves[name] = half
    save_file(halves, str(path), metadata=metadata)
    return worst


def main() -> None:
    """Convert the files named on the command line."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("paths", nargs="+", type=Path, help="safetensors files, rewritten in place")
    for path in parser.parse_args().paths:
        before = path.stat().st_size
        worst = to_half(path)
        print(f"{path}: {before} -> {path.stat().st_size} bytes, largest rounding error {worst:.2e}")


if __name__ == "__main__":
    main()
