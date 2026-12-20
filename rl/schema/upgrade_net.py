"""Widen nets of the v9 feature layout to the current one; they play as before.

The new state features (``partner_signal``) get zero weights, in the play nets, the call actors, the belief nets
and the belief nets that play nets carry::

  rl/.venv/bin/python -m rl.schema.upgrade_net OUT_DIR NET.safetensors...
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file

from rl.common.qnet import BELIEF_PREFIX
from rl.schema.spec import ACTION_FEATURE_COUNT, STATE_FEATURE_COUNT, V9_STATE_FEATURE_COUNT
from rl.schupf_calls.call_data import RECEIVED

BELIEF_INPUTS = 56 * 3
V9_INPUTS = {
    V9_STATE_FEATURE_COUNT + more for more in (0, RECEIVED, ACTION_FEATURE_COUNT, ACTION_FEATURE_COUNT + BELIEF_INPUTS)
}


def upgrade(tensors: dict[str, torch.Tensor], meta: dict[str, str]) -> None:
    """Widen the first layers in place.

    Raises:
        ValueError: No net of the v9 layout in ``tensors``.

    """
    added = STATE_FEATURE_COUNT - V9_STATE_FEATURE_COUNT
    found = False
    for prefix in ("", BELIEF_PREFIX):
        weight = tensors.get(f"{prefix}layer.0.weight")
        if weight is None or weight.shape[1] not in V9_INPUTS:
            continue
        found = True
        before, after = weight[:, :V9_STATE_FEATURE_COUNT], weight[:, V9_STATE_FEATURE_COUNT:]
        tensors[f"{prefix}layer.0.weight"] = torch.cat([before, weight.new_zeros(len(weight), added), after], 1)
        for key in (f"{prefix}layer_sizes", f"{prefix}builder.architecture"):
            if key in meta:
                sizes = json.loads(meta[key])
                meta[key] = json.dumps([sizes[0] + added, *sizes[1:]])
    if not found:
        msg = "no net of the v9 feature layout"
        raise ValueError(msg)


def main() -> None:
    """Widen the given files into a directory."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("out", type=Path)
    p.add_argument("nets", type=Path, nargs="+")
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    for path in args.nets:
        with safe_open(str(path), framework="pt", device="cpu") as reader:
            meta = dict(reader.metadata() or {})
        tensors = load_file(str(path))
        upgrade(tensors, meta)
        save_file(tensors, str(args.out / path.name), metadata=meta)
        print(args.out / path.name)


if __name__ == "__main__":
    main()
