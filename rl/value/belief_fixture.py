#!/usr/bin/env python3
"""Write the Dart parity fixture of the belief transformer: a small random net, and rows with PyTorch's outputs.

``test/agents/belief_transformer_test.dart`` checks the Dart port against it.

  rl/.venv/bin/python -m rl.value.belief_fixture --rows=rl/outputs/belief/rows/c00501.npz
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
import torch

from rl.value.belief_transformer import BeliefTransformer, export_belief, load_belief

ROWS = 12
FIXTURE = Path("test/fixtures/belief_transformer_test_net")


def main() -> None:
    """Write the net and the rows."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--rows", required=True, help="rows of value_data --moves (.npz)")
    data = np.load(p.parse_args().rows)
    torch.manual_seed(7)
    net = BeliefTransformer(structure=27, dim=16, layers=2, heads=2)
    with torch.no_grad():
        for weights in net.parameters():
            weights.normal_(0.0, 0.3)  # well away from the initial zeros, so every weight is checked
    # From the first moves of a round to its last.
    length = (data["q"][:, :, 0] >= 0).sum(1)
    pick = np.argsort(length, kind="stable")[np.linspace(0, len(length) - 1, ROWS).astype(int)]
    s, t, q = (torch.from_numpy(data[k][pick]) for k in "stq")
    export_belief(net, FIXTURE.with_suffix(".safetensors"), {})
    with torch.no_grad():
        out = load_belief(FIXTURE.with_suffix(".safetensors"))(s.float(), t, q)
    cases = [
        {
            "s": s[i].float().tolist(),
            "playedAt": t[i].tolist(),
            "moves": q[i, : int(length[pick[i]])].tolist(),
            "outputs": out[i].tolist(),
        }
        for i in range(ROWS)
    ]
    FIXTURE.with_suffix(".json").write_text(json.dumps(cases), encoding="utf-8")


if __name__ == "__main__":
    main()
