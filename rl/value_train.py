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

from qnet import QNetwork, export_safetensors, load_mlp, select_device
from rollout_train import HAND_OFFSET, PLAYED_OFFSET
from schema import STATE_FEATURE_COUNT
from training import Objective, Schedule, fit, load_rows, permute_suit_blocks, random_suit_perms

HOLDERS = 56 * 3
INPUTS = STATE_FEATURE_COUNT + HOLDERS
# --hand-features: per hand (mine, left, partner, right) the count of each
# rank / 4 (13), the four specials and the card count / 14.
HAND_FEATURES = 4 * 18
EVAL_CHUNK = 8192


def hand_features(hands: torch.Tensor) -> torch.Tensor:
    """Return rank counts / 4, specials and card count / 14 of ``hands`` (N, 56) card bitmaps: (N, 18)."""
    ranks = hands[:, :52].reshape(-1, 4, 13).sum(1) / 4
    return torch.cat([ranks, hands[:, 52:], hands.sum(1, keepdim=True) / 14], 1)


def features(
    s: torch.Tensor,
    h: torch.Tensor,
    *,
    augment: bool = False,
    hands: bool = False,
) -> torch.Tensor:
    """Build state + one-hot holders (Dart ``encodeValueFeatures``), optionally suit-relabelled.

    ``hands`` appends :func:`hand_features` of all four hands.
    """
    s = s.float()
    if augment:
        perms = random_suit_perms(len(s), s.device)
        s = permute_suit_blocks(s, perms, (HAND_OFFSET, PLAYED_OFFSET))
        h = permute_suit_blocks(h, perms, (0,))
    onehot = functional.one_hot(h.long().clamp_min(0), 3).float() * (h >= 0).unsqueeze(-1).float()
    parts = [s, onehot.reshape(len(h), HOLDERS)]
    if hands:
        mine = s[:, HAND_OFFSET : HAND_OFFSET + 56]
        parts += [hand_features(mine)] + [hand_features(onehot[:, :, k]) for k in range(3)]
    return torch.cat(parts, 1)


def predict(net: QNetwork, rows: dict[str, torch.Tensor], *, hands: bool = False) -> torch.Tensor:
    """Return the net's difference for every row, in output units."""
    n = len(rows["v"])
    with torch.no_grad():
        return torch.cat(
            [
                net(features(rows["s"][i : i + EVAL_CHUNK], rows["h"][i : i + EVAL_CHUNK], hands=hands))[:, 0]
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
    p.add_argument("--init", default="", help="start from this value net and skip the lambda = 1 stage")
    p.add_argument("--hand-features", action="store_true", help="add rank counts of all four hands (not in Dart yet)")
    p.add_argument("--no-augment", action="store_true", help="no suit-permutation augmentation")
    p.add_argument("--val-files", type=int, default=1, help="files held out (whole files: whole matches)")
    args = p.parse_args()
    if not 0 <= args.td_lambda <= 1:
        p.error("--td-lambda must be in [0, 1]")
    return args


def save(net: QNetwork, args: argparse.Namespace) -> None:
    """Export ``net`` for Dart."""
    export_safetensors(
        net,
        Path(args.output),
        target_std=args.scale,
        metadata={
            "algorithm": "value",
            "outputs": "our minus their round points without call bonuses (x target_std points)",
            "td_lambda": str(args.td_lambda),
            "relabels": str(args.relabels),
            "hand_features": str(args.hand_features),
        },
    )


def main() -> None:
    """Train and export the value net."""
    args = parse_args()
    device = select_device()
    # s stays float16 and h int8; features are built per batch.
    nfiles, tr, va = load_rows(args.data, "shvke", args.val_files, device)
    print(f"{nfiles} files: {len(tr['v'])} train / {len(va['v'])} held-out positions", flush=True)
    z_tr = tr["v"].float() / args.scale
    z_va = va["v"].float()
    print(f"held-out difference without calls: mean {float(z_va.mean()):.1f}, sd {float(z_va.std()):.1f} points")

    model = (
        load_mlp(Path(args.init)) if args.init else QNetwork(
            INPUTS + (HAND_FEATURES if args.hand_features else 0), [int(x) for x in args.hidden.split(",")], 1
        )
    ).to(device)
    target = z_tr

    def loss(idx: torch.Tensor) -> torch.Tensor:
        x = features(tr["s"][idx], tr["h"][idx], augment=not args.no_augment, hands=args.hand_features)
        return functional.mse_loss(model(x)[:, 0], target[idx])

    t0 = time.time()

    def evaluate(net: QNetwork, epoch: int) -> float:
        rmse = float(((predict(net, va, hands=args.hand_features) * args.scale - z_va) ** 2).mean().sqrt())
        print(f"  epoch {epoch + 1}: held-out difference RMSE {rmse:.1f} points [{time.time() - t0:.0f}s]", flush=True)
        return rmse

    best = float("inf")
    if args.init:
        model.eval()
        best = evaluate(model, -1)
    for stage in range(1 if args.init else 0, args.relabels + 1):
        if stage > 0:
            model.eval()
            target = td_lambda_targets(z_tr, predict(model, tr, hands=args.hand_features), tr["k"], tr["e"], args.td_lambda)
            gap = float(((target - z_tr) * args.scale).pow(2).mean().sqrt())
            print(f"stage {stage}: lambda {args.td_lambda} targets, RMS {gap:.1f} points from the results", flush=True)
        else:
            print("stage 0: lambda 1 (actual results)", flush=True)
        best = fit(
            model,
            torch.arange(len(z_tr), device=device),
            Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr),
            Objective(loss, evaluate, lambda net: save(net, args), best),
        )
    print(f"saved {args.output} (held-out RMSE {best:.1f} points)")


if __name__ == "__main__":
    main()
