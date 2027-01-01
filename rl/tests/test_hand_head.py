#!/usr/bin/env python3
"""Check that hand_head.py reads back the head it wrote (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_hand_head
"""

from __future__ import annotations

import tempfile
from pathlib import Path

import torch
from safetensors.torch import load_file, save_file

from rl.value.hand_head import HandHead, add_hands, load_head

DIM = 16


def test_load_head() -> None:
    """The head read back deals as before, and writes the same file again."""
    torch.manual_seed(3)
    head = HandHead(DIM, 8)
    with torch.no_grad():
        for p in head.parameters():
            p.normal_(0, 0.2)
    h = torch.randint(-1, 3, (20, 56))
    known = torch.where(torch.rand(20, 56) < 0.05, h, -1)
    y, m = torch.randn(20, 15, DIM), torch.randn(20, 56, 3)
    with tempfile.TemporaryDirectory() as folder:
        net, first, second = (Path(folder) / f"{name}.safetensors" for name in ("net", "first", "second"))
        save_file({"weight": torch.zeros(1)}, str(net), metadata={"kind": "test"})
        add_hands(net, head, first)
        again = load_head(first)
        add_hands(net, again, second)
        a, b = load_file(str(first)), load_file(str(second))
    assert a.keys() == b.keys()
    for name, tensor in a.items():
        torch.testing.assert_close(tensor, b[name], atol=2e-3, rtol=2e-3)
    with torch.no_grad():
        torch.testing.assert_close(head(y, m, h, known), again(y, m, h, known), atol=2e-2, rtol=2e-2)


if __name__ == "__main__":
    test_load_head()
    print("ok")
