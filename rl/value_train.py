#!/usr/bin/env python3
"""Train the value net (Dart ``ValueModel``): the round's point difference from the full deal.

Output: one number, our minus their round points WITHOUT the Tichu / Grand
Tichu bonuses (card points, or 200:0 for a double victory), x --scale.

Loss: mean squared error against a TD-lambda target. The search averages
leaf values over worlds, so the net must estimate the mean, which squared
error gives (Huber or bins would pull it toward the median).

TD-lambda: the rows of a round are in game order, r_0 ... r_L, with the
round's actual result z. Each row's target blends the net's own prediction
V at the following rows with z:

  G_L = z,    G_i = (1 - lambda) * V(r_{i+1}) + lambda * G_{i+1}

so G_i = sum_{j=i+1..L} (1 - lambda) lambda^(j-i-1) V(r_j) + lambda^(L-i) z.
lambda = 1 is the plain final result; smaller lambda trusts the net's
later estimates more, which lowers the target's variance (a call or a
double victory decided many moves later no longer swings it by 200-400
points). V and G are signed from each row's team (k): a following row of
the other team counts negated.

Stages: the first trains on lambda = 1 (an untrained net has nothing to
bootstrap from); each of the --relabels further stages freezes the current
net, recomputes every target with --td-lambda, and trains on. Held-out
RMSE is always against the actual result z.

  rl/.venv/bin/python rl/value_train.py --data='rl/outputs/value/*.npz' \\
      --output=rl/outputs/value/value.safetensors --td-lambda=0.8 --relabels=2
"""

from __future__ import annotations

import argparse
import time
from pathlib import Path

import torch
from torch.nn import functional

import value_inputs
from value_transformer import CardTransformer
from qnet import QNetwork, export_safetensors, load_mlp, select_device
from rollout_train import HAND_OFFSET, PLAYED_OFFSET
from training import Objective, Schedule, fit, load_rows, permute_suit_blocks, random_suit_perms

EVAL_CHUNK = 8192
CARDS = 56


def augmented(
    s: torch.Tensor, h: torch.Tensor, c: torch.Tensor | None = None
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor | None]:
    """Relabel the suits of a batch at random: state features, holders and (when given) card fates alike."""
    perms = random_suit_perms(len(s), s.device)
    s = permute_suit_blocks(s.float(), perms, (HAND_OFFSET, PLAYED_OFFSET))
    h = permute_suit_blocks(h, perms, (0,))
    return s, h, None if c is None else permute_suit_blocks(c, perms, (0,))


def features(
    s: torch.Tensor,
    h: torch.Tensor,
    *,
    augment: bool = False,
    inputs: str = "base",
    o: torch.Tensor | None = None,
    m: torch.Tensor | None = None,
) -> torch.Tensor:
    """Build the ``inputs`` layout (:mod:`value_inputs`; ``base`` = Dart ``encodeValueFeatures``), optionally suit-relabelled."""
    if augment:
        s, h, _ = augmented(s, h)
    return value_inputs.build(s.float(), h, inputs, o, m)


# --head factored: the round's outcome class c and the expected difference given c, g_c.
# Classes: 0 double victory us, 1 double victory them, 2 + 4 * first + last (relative
# seats; first == last never occurs). Card points settle by who is first and who is
# last alone, so E[v] = sum_c P(c) g_c with g fixed at +-200 for the double victories.
CLASSES = 18
DOUBLE = 200.0


def outcome_class(first: torch.Tensor, double: torch.Tensor, last: torch.Tensor) -> torch.Tensor:
    """Return the outcome class of each row (see ``CLASSES``)."""
    return torch.where(double < 2, double.long(), 2 + 4 * first.long() + last.long().clamp_min(0))


def value_of(out: torch.Tensor, scale: float) -> torch.Tensor:
    """Return the expected difference (output units) of raw net outputs: a scalar head or the factored head."""
    if out.shape[1] == 1:
        return out[:, 0]
    g = out[:, CLASSES : 2 * CLASSES].clone()  # (fate logits follow)
    g[:, 0], g[:, 1] = DOUBLE / scale, -DOUBLE / scale
    return (functional.softmax(out[:, :CLASSES], 1) * g).sum(1)


def forward(
    net: torch.nn.Module,
    s: torch.Tensor,
    h: torch.Tensor,
    *,
    augment: bool = False,
    inputs: str = "base",
    o: torch.Tensor | None = None,
    m: torch.Tensor | None = None,
) -> torch.Tensor:
    """Run ``net`` (an MLP on the ``inputs`` layout, or a :class:`CardTransformer`) on a batch."""
    if isinstance(net, CardTransformer):
        if augment:
            s, h, _ = augmented(s, h)
        return net(s.float(), h, m)
    return net(features(s, h, augment=augment, inputs=inputs, o=o, m=m))


def predict(net: torch.nn.Module, rows: dict[str, torch.Tensor], *, inputs: str = "base", scale: float = 100.0) -> torch.Tensor:
    """Return the net's difference for every row, in output units."""
    n = len(rows["v"])
    with torch.no_grad():
        return torch.cat(
            [
                value_of(
                    forward(
                        net,
                        rows["s"][i : i + EVAL_CHUNK],
                        rows["h"][i : i + EVAL_CHUNK],
                        inputs=inputs,
                        o=rows["o"][i : i + EVAL_CHUNK] if "o" in rows else None,
                        m=rows["m"][i : i + EVAL_CHUNK] if "m" in rows else None,
                    ),
                    scale,
                )
                for i in range(0, n, EVAL_CHUNK)
            ]
        )


def td_lambda_targets(
    z: torch.Tensor,
    v: torch.Tensor,
    team: torch.Tensor,
    last: torch.Tensor,
    lam: float,
) -> torch.Tensor:
    """Return each row's lambda-return (see the module docstring), from its own team's side.

    ``z`` the actual result, ``v`` the net's predictions, ``team`` the row's team, ``last`` 1 on a round's last
    row. Rows of a round must be contiguous and in game order, the last one flagged.
    """
    n = len(z)
    if n == 0 or not bool(last[-1]):
        msg = "rows must end with a round's last row"
        raise ValueError(msg)
    idx = torch.arange(n, device=z.device)
    ends = torch.nonzero(last.bool()).squeeze(1)
    dist = ends[torch.searchsorted(ends, idx)] - idx  # rows until the round's last
    g = z.clone()
    nxt = torch.clamp(idx + 1, max=n - 1)
    sign = torch.where(team[nxt] == team, 1.0, -1.0)
    for d in range(1, int(dist.max()) + 1):
        at = torch.nonzero(dist == d).squeeze(1)
        g[at] = sign[at] * ((1 - lam) * v[at + 1] + lam * g[at + 1])
    return g


def parse_args() -> argparse.Namespace:
    """Read the command line."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--hidden", default="512,256,128")
    p.add_argument("--epochs", type=int, default=8, help="epochs per stage")
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--batch", type=int, default=1024)
    p.add_argument("--scale", type=float, default=100.0, help="points per output unit")
    p.add_argument("--td-lambda", type=float, default=1.0, help="1 = the actual result only")
    p.add_argument("--relabels", type=int, default=0, help="TD-lambda stages after the first (lambda = 1) one")
    p.add_argument("--init", default="", help="start from this value net (.safetensors MLP or .pt transformer)")
    p.add_argument("--inputs", choices=value_inputs.LAYOUTS, default="base", help="input layout (only base in Dart)")
    p.add_argument("--arch", choices=("mlp", "transformer"), default="mlp", help="transformer: Python only")
    p.add_argument("--dim", type=int, default=128, help="transformer width")
    p.add_argument("--layers", type=int, default=4, help="transformer layers")
    p.add_argument("--hands-only", action="store_true", help="transformer: card tokens only for cards in a hand")
    p.add_argument("--context", action="store_true", help="transformer: add the endgame context to the public token")
    p.add_argument("--head", choices=("scalar", "factored"), default="scalar", help="see CLASSES")
    p.add_argument("--rank-tokens", action="store_true", help="transformer: one token per rank, not per card (3x faster)")
    p.add_argument("--plays", action="store_true", help="transformer: add value_inputs.plays to the seat tokens")
    p.add_argument("--fate", type=float, default=0.0, help="factored head: weight of the auxiliary card-fate loss")
    p.add_argument("--class-weight", type=float, default=1.0, help="factored head: weight of the outcome-class loss")
    p.add_argument(
        "--label",
        choices=("result", "avg"),
        default="result",
        help="avg: the mean of noisy playouts from each row (column a, value_data.py --playouts), scalar head, no TD",
    )
    p.add_argument("--no-augment", action="store_true", help="no suit-permutation augmentation")
    p.add_argument("--val-files", type=int, default=1, help="files held out (whole files: whole matches)")
    args = p.parse_args()
    if args.label == "avg" and (args.head != "scalar" or args.relabels or args.fate):
        p.error("--label=avg trains a scalar head on the averaged labels only (no --relabels, no --fate)")
    if not 0 <= args.td_lambda <= 1:
        p.error("--td-lambda must be in [0, 1]")
    if args.fate and args.head != "factored":
        p.error("--fate needs --head factored")
    return args


def save(net: torch.nn.Module, args: argparse.Namespace) -> None:
    """Export ``net`` for Dart (an MLP), or its weights with ``torch.save`` (a transformer)."""
    if isinstance(net, CardTransformer):
        torch.save({"state_dict": net.state_dict(), "args": vars(args)}, Path(args.output).with_suffix(".pt"))
        return
    export_safetensors(
        net,
        Path(args.output),
        target_std=args.scale,
        metadata={
            "algorithm": "value",
            "outputs": "our minus their round points without call bonuses (x target_std points)",
            "td_lambda": str(args.td_lambda),
            "relabels": str(args.relabels),
            "inputs": args.inputs,
            "head": args.head,
            "fate": str(args.fate),
        },
    )


def main() -> None:
    """Train and export the value net."""
    args = parse_args()
    device = select_device()
    # s stays float16 and h int8; features are built per batch.
    keys = (
        ("shvkefdl" if args.head == "factored" else "shvke")
        + ("o" if args.inputs == "views" else "")
        + ("m" if args.plays or args.inputs == "plays" else "")
        + ("c" if args.fate else "")
        + ("a" if args.label == "avg" else "")
    )
    nfiles, tr, va = load_rows(args.data, keys, args.val_files, device)
    print(f"{nfiles} files: {len(tr['v'])} train / {len(va['v'])} held-out positions", flush=True)
    label = "a" if args.label == "avg" else "v"
    z_tr = tr[label].float() / args.scale
    z_va = va[label].float()
    print(f"held-out {args.label} label: mean {float(z_va.mean()):.1f}, sd {float(z_va.std()):.1f} points")
    if label == "a":
        gap = float((va["a"] - va["v"]).float().pow(2).mean().sqrt())
        print(f"held-out RMS between the averaged label and the single result: {gap:.1f} points")

    outputs = 2 * CLASSES if args.head == "factored" else 1
    one = {k: tr[k][:1] for k in "som" if k in tr}
    model: torch.nn.Module = (
        CardTransformer(
            outputs,
            dim=args.dim,
            layers=args.layers,
            hands_only=args.hands_only,
            context=args.context,
            plays=args.plays,
            fate=bool(args.fate),
            rank_tokens=args.rank_tokens,
        )
        if args.arch == "transformer"
        else load_mlp(Path(args.init)) if args.init else QNetwork(
            features(one["s"], tr["h"][:1], inputs=args.inputs, o=one.get("o"), m=one.get("m")).shape[1],
            [int(x) for x in args.hidden.split(",")],
            outputs + (CARDS if args.fate and args.arch == "mlp" else 0),
        )
    ).to(device)
    if args.init and isinstance(model, CardTransformer):
        # A start without the plays input or the fate head leaves those new (zero / fresh) layers as they are,
        # and so does one with another head (e.g. factored -> scalar) for the head's output layer.
        state = model.state_dict()
        old = {
            k: v
            for k, v in torch.load(args.init, weights_only=False)["state_dict"].items()
            if not (k.startswith("head.2.") and k in state and v.shape != state[k].shape)
        }
        missing, unexpected = model.load_state_dict(old, strict=False)
        if unexpected or any(not k.startswith(("plays.", "fate.", "head.2.")) for k in missing):
            msg = f"--init does not fit: missing {missing}, unexpected {unexpected}"
            raise SystemExit(msg)
    print(f"{args.arch}: {sum(p.numel() for p in model.parameters()) / 1e6:.2f} M parameters", flush=True)
    target = z_tr

    if args.head == "factored":
        if args.relabels:
            p_msg = "--head factored trains on actual results only (no --relabels yet)"
            raise SystemExit(p_msg)
        cls_tr = outcome_class(tr["f"], tr["d"], tr["l"])
        print(f"outcome classes seen: {int(torch.bincount(cls_tr, minlength=CLASSES).gt(0).sum())} of {CLASSES}")

    def loss(idx: torch.Tensor) -> torch.Tensor:
        o = tr["o"][idx] if "o" in tr else None
        m = tr["m"][idx] if "m" in tr else None
        s, h, fate = tr["s"][idx], tr["h"][idx], tr["c"][idx] if "c" in tr else None
        if not args.no_augment:
            s, h, fate = augmented(s, h, fate)
        out = forward(model, s, h, inputs=args.inputs, o=o, m=m)
        if args.head == "scalar":
            return functional.mse_loss(out[:, 0], target[idx])
        c = cls_tr[idx]
        g = out[:, CLASSES : 2 * CLASSES].gather(1, c.unsqueeze(1))[:, 0]
        plain = c >= 2  # double victories have a fixed value
        total = args.class_weight * functional.cross_entropy(out[:, :CLASSES], c) + functional.mse_loss(
            g[plain], target[idx][plain]
        )
        if fate is not None:
            # Cards with a fate (no double victory, not the Dog) and, for a hands-only transformer, a token.
            known = fate >= 0
            if isinstance(model, CardTransformer) and model.hands_only and not model.rank_tokens:
                known &= h >= 0
                known |= (s[:, value_inputs.HAND] > 0) & (fate >= 0)
            logits = out[:, 2 * CLASSES :]
            total = total + args.fate * functional.binary_cross_entropy_with_logits(logits[known], fate[known].float())
        return total

    t0 = time.time()

    def evaluate(net: QNetwork, epoch: int) -> float:
        p = predict(net, va, inputs=args.inputs, scale=args.scale) * args.scale
        rmse = float(((p - z_va) ** 2).mean().sqrt())
        single = f", vs the single results {float(((p - va['v']) ** 2).mean().sqrt()):.1f}" if label == "a" else ""
        print(f"  epoch {epoch + 1}: held-out {args.label} RMSE {rmse:.1f} points{single} [{time.time() - t0:.0f}s]", flush=True)
        return rmse

    best = float("inf")
    if args.init:
        model.eval()
        best = evaluate(model, -1)
    # --init skips the lambda = 1 stage only when TD-lambda stages follow.
    for stage in range(1 if args.init and args.relabels else 0, args.relabels + 1):
        if stage > 0:
            model.eval()
            target = td_lambda_targets(z_tr, predict(model, tr, inputs=args.inputs, scale=args.scale), tr["k"], tr["e"], args.td_lambda)
            gap = float(((target - z_tr) * args.scale).pow(2).mean().sqrt())
            print(f"stage {stage}: lambda {args.td_lambda} targets, RMS {gap:.1f} points from the results", flush=True)
        else:
            print("stage 0: " + ("averaged playouts" if label == "a" else "lambda 1 (actual results)"), flush=True)
        best = fit(
            model,
            torch.arange(len(z_tr), device=device),
            Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr),
            Objective(loss, evaluate, lambda net: save(net, args), best),
        )
    print(f"saved {args.output} (held-out RMSE {best:.1f} points)")


if __name__ == "__main__":
    main()
