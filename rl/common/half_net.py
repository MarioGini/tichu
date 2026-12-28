"""Store nets in float16, in place: half the web app's download. For the nets in ``assets/bots`` before they ship.

Usage: rl/.venv/bin/python -m rl.common.half_net assets/bots/NET.safetensors...
"""

from __future__ import annotations

import argparse
from pathlib import Path

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file


def main() -> None:
    """Rewrite the files named on the command line."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("nets", nargs="+", type=Path)
    for path in p.parse_args().nets:
        with safe_open(str(path), framework="pt", device="cpu") as reader:
            meta = reader.metadata()
        half = {name: tensor.half().contiguous() for name, tensor in load_file(str(path)).items()}
        if not all(bool(torch.isfinite(tensor).all()) for tensor in half.values()):
            msg = f"{path}: a weight is too large for float16"
            raise ValueError(msg)
        save_file(half, str(path), metadata=meta)


if __name__ == "__main__":
    main()
