#!/usr/bin/env python3
r"""Train Tichu / Grand Tichu call-value nets (Dart ``NnTichuCallStrategy``) on ``--call-epsilon=p`` data.

x = [state, called, called * state], y = round point difference / 100.

  rl/.venv/bin/python -m rl.schupf_calls.call_train --jsonl=calls.jsonl --kind=tichu \
      --output=rl/outputs/tichu_net.safetensors
  rl/.venv/bin/python -m rl.schupf_calls.call_train --generate --episodes=3000 \
      --call-epsilon=0.2 --output-dir=rl/outputs
"""

from __future__ import annotations

import argparse
import shutil
import tempfile
from pathlib import Path

import numpy as np
import torch

from rl.common.headless_runner import run_headless_sharded
from rl.common.oracle import fit_baseline
from rl.common.qnet import QNetwork, export_safetensors, select_device
from rl.common.training import Recipe, regress
from rl.schema import SPEC
from rl.schupf_calls.call_data import FEATURES, SCALE, load_calls, load_counterfactual, with_flag

DECISION_BATCH = 256
# Both "call" and "no call" seen this often to compare them.
MIN_SAMPLES = 2


def export(model: QNetwork, path: Path, *, kind: str, val_mse: float, n: int) -> None:
    """Write a round-point-difference net (call or schupf value) for Dart."""
    export_safetensors(
        model,
        path,
        target_std=SCALE,
        metadata={
            "kind": kind,
            "target": "round_points_diff",
            "val_mse": f"{val_mse:.6f}",
            "training_rows": str(n),
            "schema_version": str(SPEC.version),
        },
    )


def train_decision(
    x1: torch.Tensor,
    x0: torch.Tensor,
    cf: torch.Tensor,
    recipe: Recipe,
    temperature: float = 0.25,
) -> QNetwork:
    """Maximise mean(cf * sigmoid((Q(call) - Q(no call)) / T)) on exact counterfactual labels."""
    torch.manual_seed(recipe.seed)
    model = QNetwork(x1.shape[1], recipe.hidden)
    opt = torch.optim.Adam(model.parameters(), lr=recipe.lr, weight_decay=1e-4)
    n = x1.shape[0]
    for _ in range(recipe.epochs):
        order = torch.randperm(n)
        for i in range(0, n, DECISION_BATCH):
            idx = order[i : i + DECISION_BATCH]
            d = (model(x1[idx]) - model(x0[idx])).squeeze(-1)
            loss = -(cf[idx] * torch.sigmoid(d / temperature)).mean() + 1e-3 * (d**2).mean()
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
    return model


def _recipe(args: argparse.Namespace, seed: int) -> Recipe:
    return Recipe([int(h) for h in args.hidden.split(",") if h], args.epochs, args.lr, seed)


def _held_out_gain(x1: torch.Tensor, x0: torch.Tensor, cf: torch.Tensor, args: argparse.Namespace) -> tuple[float, int]:
    """Return the summed gain (points) and count of the NN's calls, 2-fold held out."""
    perm = torch.from_numpy(np.random.default_rng(args.seed).permutation(x1.shape[0]))
    gain, calls = 0.0, 0
    for k in range(2):
        tr, te = perm[k::2], perm[1 - k :: 2]
        m = train_decision(x1[tr], x0[tr], cf[tr], _recipe(args, args.seed + k))
        with torch.no_grad():
            adv = (m(x1[te]) - m(x0[te])).squeeze(-1)
        gain += float((cf[te] * SCALE * (adv > 0).float()).sum())
        calls += int((adv > 0).sum())
    return gain, calls


def fit_counterfactual(
    labels: tuple[torch.Tensor, torch.Tensor, torch.Tensor],
    kind: str,
    output: Path,
    args: argparse.Namespace,
) -> None:
    """Learn the call decision from (features, counterfactual gain, heuristic call) rows."""
    feats, cf, heur = labels
    n = feats.shape[0]
    pts = cf * SCALE
    best = float(torch.clamp(pts, min=0).mean())
    heur_val = float((pts * heur.float()).mean())
    print(
        f"[{kind}] counterfactual rows={n}: heuristic calls gain {heur_val:+.1f} pts/decision, "
        f"perfect calling would gain {best:+.1f}; heuristic calls "
        f"{100 * float(heur.float().mean()):.1f}%, worth calling {100 * float((pts > 0).float().mean()):.1f}%"
    )
    x1 = torch.cat([feats, torch.ones(n, 1), feats], dim=1)
    x0 = torch.cat([feats, torch.zeros(n, 1), torch.zeros_like(feats)], dim=1)
    gain, calls = _held_out_gain(x1, x0, cf, args)
    model = train_decision(x1, x0, cf, _recipe(args, args.seed))
    print(f"[{kind}] held-out NN call rate {100 * calls / n:.1f}%")
    print(
        f"[{kind}] held-out: NN calls gain {gain / n:+.1f} pts/decision "
        f"(heuristic {heur_val:+.1f}, perfect {best:+.1f})"
    )
    export(model, output, kind=f"call_value_{kind}", val_mse=0.0, n=n)
    print(f"[{kind}] saved {output}")


def _report_heuristic(kind: str, y: torch.Tensor, heur: torch.Tensor, called: torch.Tensor) -> None:
    """Print the heuristic's value: exploration flips calls at random, so it is a fair A/B."""
    for label, mask in (("heuristic calls", heur), ("heuristic passes", ~heur)):
        c, nc = y[mask & called], y[mask & ~called]
        if c.numel() >= MIN_SAMPLES and nc.numel() >= MIN_SAMPLES:
            d = float(c.mean() - nc.mean()) * SCALE
            se = float((c.var() / c.numel() + nc.var() / nc.numel()).sqrt()) * SCALE
            print(f"[{kind}] {label} ({int(mask.sum())}): calling is worth {d:+.1f} ± {se:.1f} pts vs not calling")


def fit_kind(jsonl: Path, kind: str, output: Path, args: argparse.Namespace) -> None:
    """Train and export the ``kind`` call net from ``jsonl``."""
    feats, cf, heur_cf = load_counterfactual(jsonl, kind)
    if feats.shape[0] > 0 and not args.no_counterfactual:
        fit_counterfactual((feats, cf, heur_cf), kind, output, args)
        return
    x, y, heur, orc = load_calls(jsonl, kind)
    called = x[:, FEATURES].bool()  # the 0/1 call flag
    if not args.no_oracle and bool(orc.any()):
        # Subtract what the full deal predicts (PerfectDou).
        y -= fit_baseline(torch.cat([x[:, :FEATURES], orc], dim=1), y, seed=args.seed, label=kind)
    print(
        f"[{kind}] rows={x.shape[0]}  called={int(called.sum())}  "
        f"mean R | call={float(y[called].mean()) if called.any() else float('nan'):+.3f}  "
        f"| no call={float(y[~called].mean()):+.3f}  (x{SCALE:.0f} pts)"
    )
    _report_heuristic(kind, y, heur, called)
    model, mse = regress(x, y, _recipe(args, args.seed))
    with torch.no_grad():
        adv = (model(with_flag(x, 1.0)) - model(with_flag(x, 0.0))).squeeze(-1) * SCALE
    nn_calls = adv > args.margin
    print(
        f"[{kind}] val_mse={mse:.4f} (var={float(y.var()):.4f})  "
        f"NN would call {100 * float(nn_calls.float().mean()):.1f}% "
        f"(heuristic {100 * float(heur.float().mean()):.1f}%), "
        f"agreement {100 * float((nn_calls == heur).float().mean()):.1f}%  "
        f"adv median={float(adv.median()):+.1f} pts"
    )
    export(model, output, kind=f"call_value_{kind}", val_mse=mse, n=x.shape[0])
    print(f"[{kind}] saved {output}")


def _generate(args: argparse.Namespace, jsonl: Path) -> None:
    base = [f"--target-score={args.target_score}", "--format=bc-jsonl", f"--call-epsilon={args.call_epsilon}"]
    if args.nn_policy:
        base.append(f"--nn-policy={args.nn_policy}")
    print(f"Generating {args.episodes} episodes with call-epsilon={args.call_epsilon}...")
    run_headless_sharded(
        base_args=base,
        seed=args.seed,
        episodes=args.episodes,
        output_path=jsonl,
        shards=args.shards or None,
    )


def main() -> None:
    """Parse the arguments, generate data if asked, train the call nets."""
    p = argparse.ArgumentParser(description="Train Tichu / Grand Tichu call-value nets")
    p.add_argument("--jsonl", default="", help="bc-jsonl with call rows (else --generate)")
    p.add_argument("--keep-jsonl", default="", help="Copy generated data here for reuse")
    p.add_argument("--generate", action="store_true")
    p.add_argument("--episodes", type=int, default=3000)
    p.add_argument("--target-score", type=int, default=1000)
    p.add_argument("--call-epsilon", type=float, default=0.2)
    p.add_argument("--nn-policy", default="", help="Play policy used during data generation")
    p.add_argument("--seed", type=int, default=4242)
    p.add_argument("--shards", type=int, default=0)
    p.add_argument("--kind", choices=["tichu", "grand", "pre", "all"], default="all", help="pre = Tichu before schupf")
    p.add_argument("--output", default="", help="Output file (single --kind)")
    p.add_argument("--output-dir", default="rl/outputs")
    p.add_argument("--hidden", default="128,64")
    p.add_argument("--epochs", type=int, default=30)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--margin", type=float, default=0.0, help="Report threshold (pts)")
    p.add_argument("--no-oracle", action="store_true", help="Train on raw R (no oracle baseline)")
    p.add_argument("--no-counterfactual", action="store_true", help="Ignore exact counterfactual labels")
    args = p.parse_args()
    select_device()

    cleanup: Path | None = None
    if args.jsonl:
        jsonl = Path(args.jsonl)
    else:
        if not args.generate:
            p.error("pass --jsonl or --generate")
        cleanup = Path(tempfile.mkdtemp(prefix="tichu_calls_"))
        jsonl = cleanup / "calls.jsonl"
        _generate(args, jsonl)
        if args.keep_jsonl:
            Path(args.keep_jsonl).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(jsonl, args.keep_jsonl)

    kinds = ["tichu", "grand", "pre"] if args.kind == "all" else [args.kind]
    try:
        for kind in kinds:
            single = args.output and len(kinds) == 1
            fit_kind(
                jsonl, kind, Path(args.output) if single else Path(args.output_dir) / f"{kind}_net.safetensors", args
            )
    finally:
        if cleanup is not None:
            shutil.rmtree(cleanup, ignore_errors=True)


if __name__ == "__main__":
    main()
