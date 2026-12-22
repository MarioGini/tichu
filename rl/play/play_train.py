#!/usr/bin/env python3
r"""Train the transformer play net (:mod:`play_transformer`) on the value-search AI's decisions (expert iteration).

The value-search AI (``headless --ai=value-search:...``) evaluates its
candidate moves by sequential halving: rollouts in belief-weighted worlds,
cut after a few actions and finished by the value net. Each searched
decision gives a target for the play net, as in AlphaZero / Gumbel MuZero:

- Q: the search's mean value (points, us minus them) of every candidate it
  evaluated, weighted by its number of worlds (a candidate dropped in the
  first halving round counts little);
- value (auxiliary): the round's actual difference, through the trunk's
  value head.

The play net then replaces v10's play net as the search's prior and
candidate filter (and plays where the search does not run); the next
generation of decisions comes from the improved AI.

Rows (``headless --play-rows`` JSON lines, or npz with these columns; N decisions, M actions):

  s      (N, 191)    state features (the value net's s[:191]; the JSON lines hold them all)
  p      (N, 56, 3)  beliefs: left / partner / right holds the card (0 for mine and played)
  z      (N,)        the round's actual difference, from the deciding team (points, no call bonuses)
  starts (N + 1,)    decision i's actions are rows starts[i]:starts[i + 1] of the action columns
  pick   (N,)        the search's choice, an index into the decision's actions
  w      (M, 14)     the action's cards per rank token (13 ranks, specials) / 4
  f      (M, 58)     the action's features (Dart FeatureEncoder.writeActionFeatures; the pass included)
  q      (M,)        the search's mean value of the action (points; NaN = not evaluated)
  n      (M,)        worlds the action was evaluated in

  rl/.venv/bin/python -m rl.play.play_train --data='rl/outputs/play/*.npz' \
      --value-net=rl/outputs/value_td_nets/rk_all.pt --belief-net=assets/bots/tichu_belief_v2.safetensors \
      --output=rl/outputs/play/play.safetensors
"""

from __future__ import annotations

import argparse
import json
import time
from pathlib import Path
from typing import cast

import numpy as np
import torch
from safetensors.torch import save_file

from rl.common.qnet import BELIEF_PREFIX, QNetwork, load_belief_net, mlp_tensors, select_device
from rl.common.training import Objective, Schedule, expand, fit
from rl.play.play_transformer import ACTION_FEATURES, ACTION_TOKENS, PlayTransformer
from rl.value.value_train import CLASSES, value_of
from rl.value.value_transformer import Layout

STATE = 191  # the state features the trunk reads
COLUMNS = ("s", "p", "z", "starts", "pick", "w", "f", "q", "n")


def read_jsonl(path: Path) -> dict[str, np.ndarray]:
    """Return the columns of ``headless --play-rows`` lines (one decision each; null means become NaN)."""
    decisions = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line]
    counts = [len(d["q"]) for d in decisions]
    return {
        "s": np.array([d["s"][:STATE] for d in decisions], np.float32),
        "p": np.array([d["p"] for d in decisions], np.float32),
        "z": np.array([d["z"] for d in decisions], np.float32),
        "pick": np.array([d["pick"] for d in decisions], np.int64),
        "starts": np.concatenate([[0], np.cumsum(counts)]).astype(np.int64),
        "w": np.array([w for d in decisions for w in d["w"]], np.float32).reshape(-1, ACTION_TOKENS),
        "f": np.array([f for d in decisions for f in d["f"]], np.float32).reshape(-1, ACTION_FEATURES),
        "q": np.array([np.nan if q is None else q for d in decisions for q in d["q"]], np.float32),
        "n": np.array([n for d in decisions for n in d["n"]], np.int64),
    }


def read(path: Path) -> dict[str, np.ndarray]:
    """Return a row file's columns: an npz, or the JSON lines ``headless --play-rows`` writes."""
    if path.suffix == ".jsonl":
        return read_jsonl(path)
    with np.load(path) as d:
        return {k: d[k] for k in COLUMNS}


def load(files: list[Path]) -> dict[str, torch.Tensor]:
    """Concatenate row files (``starts`` re-based onto the joined action columns)."""
    parts: dict[str, list[np.ndarray]] = {k: [] for k in COLUMNS}
    actions = 0
    for i, path in enumerate(files):
        d = read(path)
        starts = d["starts"].astype(np.int64)
        parts["starts"].append(starts[:-1] + actions if i < len(files) - 1 else starts + actions)
        actions += int(starts[-1])
        for k in COLUMNS:
            if k != "starts":
                parts[k].append(d[k])
    rows = {k: torch.from_numpy(np.concatenate(v)) for k, v in parts.items()}
    rows["s"], rows["p"], rows["w"], rows["f"] = (rows[k].float() for k in "spwf")
    return rows


def batch(rows: dict[str, torch.Tensor], idx: torch.Tensor) -> dict[str, torch.Tensor]:
    """Return decisions ``idx`` and their actions back to back, with each action's ``owner`` (batch row)."""
    first, end = rows["starts"][idx], rows["starts"][idx + 1]
    counts = end - first
    begin = torch.cumsum(counts, 0) - counts  # each decision's first action in the batch
    owner = torch.repeat_interleave(torch.arange(len(idx)), counts)
    actions = torch.repeat_interleave(first - begin, counts) + torch.arange(int(counts.sum()))
    out = {k: rows[k][idx] for k in ("s", "p", "z", "pick")}
    out |= {k: rows[k][actions] for k in ("w", "f", "q", "n")}
    out["owner"] = owner
    out["pick_row"] = begin + out["pick"]
    return out


def losses(net: PlayTransformer, b: dict[str, torch.Tensor], scale: float) -> tuple[torch.Tensor, torch.Tensor]:
    """Return (play loss: world-weighted MSE of Q on the evaluated actions, value loss), in output units."""
    value, q = net(b["s"], b["p"], b["w"], b["f"], b["owner"])
    seen = ~torch.isnan(b["q"])
    weight = b["n"][seen].float()
    play = cast("torch.Tensor", (weight * (q[seen] - b["q"][seen] / scale) ** 2).sum() / weight.sum().clamp_min(1))
    return play, ((value_of(value, scale) - b["z"].float() / scale) ** 2).mean()


def parse_args() -> argparse.Namespace:
    """Read the command line."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--value-net", required=True, help="value_train.py .pt to start the trunk from")
    p.add_argument(
        "--belief-net",
        required=True,
        help="the belief net of the AI that wrote the rows (their p); the exported play net carries it",
    )
    p.add_argument("--epochs", type=int, default=4)
    p.add_argument("--batch", type=int, default=256, help="decisions per batch")
    p.add_argument("--lr", type=float, default=3e-4)
    p.add_argument("--value-weight", type=float, default=0.5, help="weight of the auxiliary value loss")
    p.add_argument("--val-files", type=int, default=2)
    return p.parse_args()


def export(net: PlayTransformer, args: dict[str, object], output: Path, belief: QNetwork) -> None:
    """Write the weights and shape for Dart (``PlayTransformer.fromSafetensorsBytes``).

    The file carries ``belief``, the belief net whose holder probabilities the rows' ``p`` are, so the play net
    always runs with the belief it was trained with.
    """
    tensors = {k: v.detach().float().contiguous() for k, v in net.state_dict().items() if ".fate." not in k}
    belief_tensors, belief_meta = mlp_tensors(belief, BELIEF_PREFIX)
    tensors |= belief_tensors
    first = net.trunk.encoder.layers[0]
    meta = {
        "kind": "play_transformer",
        "tokens": "rank",
        "context": json.dumps(net.trunk.layout.context),
        "dim": str(first.self_attn.embed_dim),
        "heads": str(first.self_attn.num_heads),
        "layers": str(len(net.trunk.encoder.layers)),
        "head": str(args.get("head", "scalar")),
        "scale": str(args.get("scale", 100.0)),
        "action_features": str(ACTION_FEATURES),
        "action_tokens": str(ACTION_TOKENS),
    } | belief_meta
    output.parent.mkdir(parents=True, exist_ok=True)
    save_file(tensors, str(output), metadata=meta)


def build(value_net: Path) -> tuple[PlayTransformer, dict[str, object]]:
    """Return a play net whose trunk and value head start from ``value_net`` and that net's arguments."""
    saved = torch.load(value_net, map_location="cpu", weights_only=False)
    vargs = cast("dict[str, object]", saved["args"])
    if not vargs.get("rank_tokens"):
        msg = f"{value_net}: the play net needs a rank-token value net"
        raise SystemExit(msg)
    layout = Layout(hands_only=True, context=bool(vargs.get("context")), rank_tokens=True)
    outputs = 2 * CLASSES if vargs.get("head") == "factored" else 1
    net = PlayTransformer(outputs, layout, dim=int(str(vargs["dim"])), layers=int(str(vargs["layers"])))
    state = {k: v for k, v in saved["state_dict"].items() if not k.startswith("fate.")}
    net.trunk.load_state_dict(state)
    return net, vargs


def main() -> None:
    """Train and export the play net."""
    args = parse_args()
    device = select_device()
    files = expand(args.data)
    if len(files) <= args.val_files:
        msg = f"{args.data}: {len(files)} files, need more than --val-files={args.val_files}"
        raise SystemExit(msg)
    belief = load_belief_net(Path(args.belief_net))
    va, tr = load(files[: args.val_files]), load(files[args.val_files :])
    net, vargs = build(Path(args.value_net))
    net.to(device)
    scale = float(str(vargs.get("scale", 100.0)))
    print(f"{len(tr['pick'])} train / {len(va['pick'])} held-out decisions", flush=True)
    t0 = time.time()
    value_weight = float(args.value_weight)

    def loss(idx: torch.Tensor) -> torch.Tensor:
        b = {k: v.to(device) for k, v in batch(tr, idx.cpu()).items()}
        play, value = losses(net, b, scale)
        return play + value_weight * value

    def evaluate(model: PlayTransformer, epoch: int) -> float:
        with torch.no_grad():
            b = {k: v.to(device) for k, v in batch(va, torch.arange(len(va["pick"]))).items()}
            play, value = losses(model, b, scale)
            _, q = model(b["s"], b["p"], b["w"], b["f"], b["owner"])
            best = torch.full((len(b["pick"]),), -torch.inf, device=device).scatter_reduce(0, b["owner"], q, "amax")
            agree = float((q[b["pick_row"]] >= best).float().mean())
        rmse = float(play.sqrt()) * scale
        print(
            f"  epoch {epoch + 1}: held-out Q RMSE {rmse:.1f} points, value RMSE {float(value.sqrt()) * scale:.1f}, "
            f"search pick agreement {agree:.1%} [{time.time() - t0:.0f}s]",
            flush=True,
        )
        return rmse

    def on_best(model: PlayTransformer) -> None:
        torch.save({"state_dict": model.state_dict(), "args": vargs}, Path(args.output).with_suffix(".pt"))
        export(model, vargs, Path(args.output), belief)

    net.eval()
    best = evaluate(net, -1)
    fit(
        net,
        torch.arange(len(tr["pick"]), device=device),
        Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr),
        Objective(loss, evaluate, on_best, best),
    )


if __name__ == "__main__":
    main()
