#!/usr/bin/env python3
"""Export a rank-token value transformer (``value_train.py --arch transformer --rank-tokens``) for Dart.

Writes the weights as float32 safetensors with the net's shape in the metadata
(``lib/agents/nn/value_transformer.dart`` reads it), and optionally parity
fixtures: rows (state features s, holders h) with the outputs and the value
PyTorch computes for them, which ``test/agents/value_transformer_test.dart``
checks the Dart port against.

  rl/.venv/bin/python -m rl.value.value_export --net=rl/outputs/value_td_nets/rk_tf.pt
      --output=assets/bots/tichu_value_rk1.safetensors --fixtures=test/fixtures/value_transformer_rk.json
      --rows rl/outputs/value_sf/sf00001.npz rl/outputs/value_end20b/sp0001.npz

(one command line).
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import cast

import numpy as np
import torch
from safetensors.torch import save_file

from rl.value.value_train import CLASSES, forward, value_of
from rl.value.value_transformer import CardTransformer, Layout

FIXTURE_ROWS = 24


def load(path: Path) -> tuple[CardTransformer, dict[str, object]]:
    """Load a saved transformer (``value_train.py`` .pt) and its training arguments."""
    saved = torch.load(path, weights_only=False)
    args = cast("dict[str, object]", saved["args"])
    if not args.get("rank_tokens"):
        msg = f"{path}: only rank-token transformers run in Dart (train with --rank-tokens)"
        raise SystemExit(msg)
    if args.get("plays"):
        msg = f"{path}: the plays input is not in Dart yet"
        raise SystemExit(msg)
    layout = Layout(hands_only=True, context=bool(args.get("context")), fate=bool(args.get("fate")), rank_tokens=True)
    outputs = 2 * CLASSES if args.get("head") == "factored" else 1
    net = CardTransformer(outputs, layout, dim=int(str(args["dim"])), layers=int(str(args["layers"])))
    net.load_state_dict(saved["state_dict"])
    return net.eval(), args


def test_net() -> tuple[CardTransformer, dict[str, object]]:
    """A small random rank-token net (seeded; with context, factored head) for the Dart parity test."""
    torch.manual_seed(7)
    layout = Layout(hands_only=True, context=True, rank_tokens=True)
    net = CardTransformer(2 * CLASSES, layout, dim=16, layers=2, heads=2)
    with torch.no_grad():
        for p in net.parameters():
            p.normal_(0.0, 0.3)  # well away from the zero / one initial values, so every weight is checked
    return net.eval(), {"head": "factored", "scale": 100.0}


def export(net: CardTransformer, args: dict[str, object], output: Path) -> None:
    """Write ``net``'s weights and shape (fate head left out: Dart reads the value only)."""
    tensors = {k: v.detach().float().contiguous() for k, v in net.state_dict().items() if not k.startswith("fate.")}
    first = net.encoder.layers[0]
    meta = {
        "kind": "value_transformer",
        "tokens": "rank",
        "context": json.dumps(net.layout.context),
        "dim": str(first.self_attn.embed_dim),
        "heads": str(first.self_attn.num_heads),
        "layers": str(len(net.encoder.layers)),
        "head": str(args.get("head", "scalar")),
        "scale": str(args.get("scale", 100.0)),
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    save_file(tensors, str(output), metadata=meta)


def fixtures(net: CardTransformer, args: dict[str, object], rows: list[Path], output: Path) -> None:
    """Write rows spread over the files (early and late positions) with PyTorch's outputs and value."""
    s, h = [], []
    for path in rows:
        data = np.load(path)
        pick = np.linspace(0, len(data["v"]) - 1, FIXTURE_ROWS // len(rows)).astype(int)
        s.append(data["s"][pick])
        h.append(data["h"][pick])
    batch = {"s": torch.from_numpy(np.concatenate(s)).float(), "h": torch.from_numpy(np.concatenate(h))}
    scale = float(str(args.get("scale", 100.0)))
    with torch.no_grad():
        out = forward(net, batch)[:, : 2 * CLASSES if args.get("head") == "factored" else 1]
        value = value_of(out, scale) * scale
    cases = [
        {
            "s": batch["s"][i].tolist(),
            "h": batch["h"][i].tolist(),
            "outputs": out[i].tolist(),
            "value": float(value[i]),
        }
        for i in range(len(batch["s"]))
    ]
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(cases), encoding="utf-8")


def main() -> None:
    """Export the net (and the fixtures)."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--net", default="", help="value_train.py transformer (.pt)")
    p.add_argument("--test-net", action="store_true", help="export a small random net instead (Dart parity test)")
    p.add_argument("--output", required=True, help="safetensors for Dart")
    p.add_argument("--fixtures", default="", help="also write parity fixtures (JSON) here")
    p.add_argument("--rows", nargs="*", default=[], help="value rows (.npz) the fixtures come from")
    args = p.parse_args()
    if bool(args.net) == args.test_net:
        p.error("give --net or --test-net")
    net, train_args = test_net() if args.test_net else load(Path(args.net))
    export(net, train_args, Path(args.output))
    print(f"wrote {args.output} ({sum(p.numel() for p in net.parameters()) / 1e6:.2f} M parameters)")
    if args.fixtures:
        if not args.rows:
            p.error("--fixtures needs --rows")
        fixtures(net, train_args, [Path(r) for r in args.rows], Path(args.fixtures))
        print(f"wrote {args.fixtures} ({FIXTURE_ROWS} rows)")


if __name__ == "__main__":
    main()
