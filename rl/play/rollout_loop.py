#!/usr/bin/env python3
"""Rollout policy iteration for the play net (the loop that produced v4 to v6).

Each iteration: 1) the best bot plays the fixed nets, the league, the heuristic variants and itself,
with every legal action of sampled decisions played out (``headless --rollout-rate``); 2)
``rollout_train.py`` trains a candidate on the data of all iterations; 3) the candidate must beat the
best net in a duplicate duel by ``--promote-z`` standard errors, then again on fresh deals
(``--gate=panel``: the mean gain over best + fixed nets + league instead).

``--league=K`` adds the K newest earlier best nets to the opponents. ``--schupf-episodes`` /
``--schupf-label-run`` retrain the schupf net. ``--upload-run`` stores the data in Supabase.
Every step is skipped when its output exists, so the loop can be restarted after a crash.

  rl/.venv/bin/python -m rl.play.rollout_loop --out-dir=rl/outputs/v11 --iterations=3 \
      --init-policy=assets/bots/tichu_q_v10.safetensors \
      --opponent-nets=assets/bots/tichu_q_v10.safetensors --upload-run=v11
"""

from __future__ import annotations

import argparse
import hashlib
import json
import lzma
import re
import shlex
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any

import numpy as np

from rl.common.headless_runner import REPO_ROOT, run_headless_sharded
from rl.data.training_data_store import delete_files, download, manifest, upload_file
from rl.eval.duel import duel as _duel
from rl.play.rollout_train import load, save_npz

if TYPE_CHECKING:
    from collections.abc import Callable

SCHUPF = "assets/bots/tichu_schupf_v5.safetensors"
EVEN = 50.0  # win rate of equal bots, in percent
PANEL_SEED = 4242
# Storage must never stop training: network and file errors (OSError), HTTP errors (RuntimeError),
# unexpected responses (ValueError, KeyError).
STORAGE_ERRORS = (OSError, RuntimeError, ValueError, KeyError)

# Finished duels by (A, B, deals, seed), so a restarted loop does not replay them (main sets the file).
_DUEL_CACHE: list[Path] = []


def duel(a: list[str], b: list[str], *, deals: int, seed: int, shards: int) -> dict[str, Any]:
    """Run a duplicate duel, or return its cached result."""
    key = json.dumps([a, b, deals, seed])
    path = _DUEL_CACHE[0] if _DUEL_CACHE else None
    cache = json.loads(path.read_text()) if path and path.exists() else {}
    if key in cache:
        return cache[key]
    r = _duel(a, b, deals=deals, seed=seed, shards=shards)
    if path:
        cache = json.loads(path.read_text()) if path.exists() else {}
        cache[key] = r
        path.write_text(json.dumps(cache, indent=1))
    return r


def generate(out: Path, *, seed: int, episodes: int, shards: int, args: list[str]) -> Path | None:
    """Write one sharded rollout-labelled run as an npz cache; return it (None if it existed)."""
    if out.exists():
        return None
    jsonl = out.with_suffix(".jsonl")
    t0 = time.time()
    run_headless_sharded(
        base_args=["--format=bc-jsonl", "--record-games", *args],
        seed=seed,
        episodes=episodes,
        output_path=jsonl,
        shards=shards,
    )
    data = load([jsonl])
    tmp = out.with_suffix(".tmp.npz")
    save_npz(data, tmp)
    # The replayable game records go next to the cache: any future feature can be rebuilt from them.
    games = out.with_suffix(".games.jsonl.xz")
    with jsonl.open("r", encoding="utf-8") as fh, lzma.open(games.with_suffix(".tmp"), "wt") as gz:
        for line in fh:
            if '"game_record"' in line:
                gz.write(line)
    games.with_suffix(".tmp").rename(games)
    tmp.rename(out)
    jsonl.unlink()
    print(f"   {out.name}: {data.num_decisions} decisions ({time.time() - t0:.0f}s)", flush=True)
    return out


def sync_data(run: str, data_dir: Path) -> None:
    """Fetch the data files other machines uploaded to ``run``."""
    try:
        before = len(list(data_dir.glob("*.npz")))
        download(run, data_dir)
        print(f"   synced {len(list(data_dir.glob('*.npz'))) - before} new files from {run}", flush=True)
    except STORAGE_ERRORS as e:
        print(f"   sync from {run} failed: {e}", flush=True)


def _decisions(path: Path) -> int:
    with np.load(path) as d:
        return int(d["starts"].size - 1)


def _rows(path: Path) -> int:
    with path.open(encoding="utf-8") as f:
        return sum(1 for _ in f)


def _iteration_key(f: Path) -> tuple[int, str]:
    m = re.match(r"it(\d+)_", f.name)
    return (int(m.group(1)) if m else -1, f.name)


def data_window(
    files: list[Path],
    max_decisions: int,
    prune_run: str,
    count: Callable[[Path], int] = _decisions,
) -> list[Path]:
    """Keep the newest files up to ``max_decisions``; delete the rest (and from ``prune_run``'s store)."""
    keep, total = [], 0
    for f in sorted(files, key=_iteration_key, reverse=True):
        if total >= max_decisions:
            break
        keep.append(f)
        total += count(f)
    drop = [f for f in files if f not in keep]
    if drop:
        print(f"   data window: {total} decisions in {len(keep)} files, dropping {len(drop)} older files", flush=True)
        if prune_run:
            try:
                names = {f"{prune_run}/{f.name}" for f in drop}
                delete_files([r for r in manifest(prune_run) if r["path"] in names])
            except STORAGE_ERRORS as e:
                print(f"   pruning the store failed: {e}", flush=True)
        for f in drop:
            f.unlink()
    return sorted(keep)


def upload(path: Path | None, run: str, policy: Path) -> bool:
    """Store a new data file and its game records; return whether it worked."""
    if path is None:  # generated in an earlier (interrupted) run
        return False
    try:
        upload_file(path, run=run, policy=policy)
        games = path.with_suffix(".games.jsonl.xz")
        if games.exists():
            upload_file(games, run=run)
    except STORAGE_ERRORS as e:
        print(f"   upload of {path.name} failed: {e}", flush=True)
        return False
    return True


def _net_key(path: Path) -> str:
    return hashlib.sha1(Path(path).read_bytes(), usedforsecurity=False).hexdigest()[:12]


@dataclass
class Loop:
    """The loop's settings, directories and history."""

    args: argparse.Namespace
    out: Path
    best: Path
    cur_schupf: Path  # the learner's schupf net (the retrain may replace it)
    history: list[dict[str, Any]]
    opponents: list[str]  # heuristic specs
    fixed_nets: list[str]
    own_schupf: list[str]  # the learner's schupf flags
    opp_schupf: list[str]  # the fixed nets' schupf flags
    best_schupf: list[str]  # the best net's schupf flags as the duel opponent

    @property
    def data_dir(self) -> Path:
        """Directory of the rollout data."""
        return self.out / "data"

    @property
    def nets(self) -> Path:
        """Directory of the candidates."""
        return self.out / "nets"

    @property
    def pool_dir(self) -> Path:
        """Directory of the league."""
        return self.out / "pool"

    def duel(self, a: list[str], b: list[str], *, seed: int, deals: int | None = None) -> dict[str, Any]:
        """Run (or recall) a duel with this loop's shards and duel size."""
        return duel(a, b, deals=deals or self.args.duel_deals, seed=seed, shards=self.args.shards)


def publish_job(lp: Loop, it: int, opponent_nets: list[str], common_args: list[str]) -> None:
    """Publish the nets and ``job.json`` that data workers (rl/data/data_worker.py) need for this iteration."""
    args = lp.args
    stage = lp.out / "publish"
    files = {"best.safetensors": lp.best}
    if args.schupf_net:
        files["schupf.safetensors"] = Path(args.schupf_net)
        files["schupf_label.safetensors"] = Path(args.schupf_net)  # --mode=schupf labels with it
    if args.opponent_schupf_net:
        files["opp_schupf.safetensors"] = Path(args.opponent_schupf_net)
    for i, net in enumerate(opponent_nets):
        files[f"opp{i}.safetensors"] = Path(net)
    job = {
        "iteration": it,
        "opponents": [f"opp{i}.safetensors" for i in range(len(opponent_nets))],
        "schupf": "schupf.safetensors" if args.schupf_net else "",
        "opponent_schupf": "opp_schupf.safetensors" if args.opponent_schupf_net else "",
        "args": common_args,
    }
    try:
        stage.mkdir(exist_ok=True)
        for name, src in files.items():
            shutil.copy2(src, stage / name)
        (stage / "job.json").write_text(json.dumps(job, indent=1))
        for name in [*files, "job.json"]:
            upload_file(stage / name, run=args.publish_run)
    except STORAGE_ERRORS as e:
        print(f"   publishing the job failed: {e}", flush=True)


def panel_gate(lp: Loop, entry: dict[str, Any], cand: Path, vs_best: dict[str, Any], opponent_nets: list[str]) -> bool:
    """Promote on the mean gain over {best} + opponent nets, each pair on the same deals."""
    args = lp.args
    cache_path = lp.out / "best_panel.json"
    cache = json.loads(cache_path.read_text()) if cache_path.exists() else {}
    bkey = _net_key(lp.best) + ":" + _net_key(Path(args.schupf_net)) if args.schupf_net else _net_key(lp.best)
    gains = [(vs_best["win_rate"] - EVEN, vs_best["win_rate_se"])]
    for net in opponent_nets:
        r = lp.duel(
            [f"--nn-policy={cand}", *lp.own_schupf], [f"--opponent-policy={net}", *lp.opp_schupf], seed=PANEL_SEED
        )
        entry[f"vs_net[{Path(net).stem}]"] = r
        k = bkey + "|" + _net_key(Path(net))
        if k not in cache:
            cache[k] = lp.duel(
                [f"--nn-policy={lp.best}", *lp.own_schupf],
                [f"--opponent-policy={net}", *lp.opp_schupf],
                seed=PANEL_SEED,
            )
            cache_path.write_text(json.dumps(cache, indent=2))
        b = cache[k]
        gains.append((r["win_rate"] - b["win_rate"], (r["win_rate_se"] ** 2 + b["win_rate_se"] ** 2) ** 0.5))
        print(f"   vs {Path(net).stem}: {r['win_rate']:.1f}% (best {b['win_rate']:.1f}%)", flush=True)
    mean = sum(g for g, _ in gains) / len(gains)
    se = sum(s * s for _, s in gains) ** 0.5 / len(gains)
    entry["panel"] = {"gain": mean, "se": se, "n": len(gains)}
    print(f"   panel gain {mean:+.2f} pp ± {se:.2f} over {len(gains)} opponents", flush=True)
    # Also not losing head to head: a panel gain can come from exploiting older nets.
    return bool(mean > args.promote_z * se and vs_best["win_rate"] >= EVEN)


def _worker_labels(args: argparse.Namespace, sdir: Path) -> list[Path] | None:
    """Return the newest worker label files (None if too few rows)."""
    ldir = sdir / "labels"
    try:
        download(args.schupf_label_run, ldir)
    except STORAGE_ERRORS as e:
        print(f"   schupf label sync failed: {e}", flush=True)
    files = data_window(sorted(ldir.glob("*.jsonl")), 2 * args.schupf_label_rows, args.schupf_label_run, count=_rows)
    # Train on the newest labels only; the rest of the window stays for the next retrain.
    train, rows = [], 0
    for f in sorted(files, reverse=True):
        if rows >= args.schupf_label_rows:
            break
        train.append(f)
        rows += _rows(f)
    if rows < args.schupf_label_rows // 2:
        print(f"   schupf retrain skipped: {rows} label rows", flush=True)
        return None
    print(f"   schupf retrain on {rows} label rows ({len(train)} files)", flush=True)
    return sorted(train)


def _schupf_ext(args: argparse.Namespace) -> list[str]:
    return ["--schupf-extended"] if args.schupf_extended else []


def _schupf_labels(args: argparse.Namespace, it: int, play_net: Path, cur_schupf: Path, sdir: Path) -> list[Path]:
    """Write the exact schupf labels of the new best's self-play; return the last two iterations' files."""
    ext = _schupf_ext(args)
    for k in range(max(1, args.schupf_episodes // args.schupf_chunk)):
        f = sdir / f"it{it:02d}_cf{k:02d}.jsonl"
        if f.exists():
            continue
        tmp = f.with_suffix(".tmp")
        run_headless_sharded(
            base_args=[
                "--format=bc-jsonl",
                "--skip-play-rows",
                "--schupf-rollout-rate=1",
                f"--target-score={args.target_score}",
                "--epsilon=0",
                f"--nn-policy={play_net}",
                f"--schupf-net={cur_schupf}",
                *ext,
                *(["--schupf-label-extended", "--schupf-candidates=20"] if ext else []),
            ],
            seed=args.seed + 10_000 * it + 7000 + 10 * k,
            episodes=args.schupf_chunk,
            output_path=tmp,
            shards=args.shards,
        )
        tmp.rename(f)
        print(f"   schupf labels {f.name}", flush=True)
    files = sorted(sdir.glob("*_cf*.jsonl"))
    its = sorted({x.name[:4] for x in files})[-2:]
    return [x for x in files if x.name[:4] in its]


def retrain_schupf(lp: Loop, it: int, play_net: Path) -> dict[str, Any] | None:
    """Train a new schupf net on exact labels; adopt it if it wins a duel."""
    args = lp.args
    sdir = lp.data_dir.parent / "schupf"
    sdir.mkdir(exist_ok=True)
    ext = _schupf_ext(args)
    files = (
        _worker_labels(args, sdir) if args.schupf_label_run else _schupf_labels(args, it, play_net, lp.cur_schupf, sdir)
    )
    if files is None:
        return None
    new = sdir / f"it{it:02d}_schupf.safetensors"
    if not new.exists():
        cmd = [
            sys.executable,
            "-m",
            "rl.schupf_calls.schupf_cf_train",
            "--jsonl=" + ",".join(str(x) for x in files),
            f"--output={new}",
        ]
        res = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True, check=False)
        if res.returncode != 0:
            raise RuntimeError(res.stdout + res.stderr)
    r = lp.duel(
        [f"--nn-policy={play_net}", f"--schupf-net={new}", *ext],
        [
            f"--opponent-policy={play_net}",
            f"--opponent-schupf-net={lp.cur_schupf}",
            *(["--opponent-schupf-extended"] if ext else []),
        ],
        seed=5151 + it,
    )
    adopted = r["win_rate"] - EVEN > args.promote_z * r["win_rate_se"]
    print(
        f"   new schupf vs current: {r['win_rate']:.1f}% ± {r['win_rate_se']:.1f} -> "
        f"{'ADOPTED' if adopted else 'kept current'}",
        flush=True,
    )
    if adopted:
        shutil.copy2(lp.cur_schupf, sdir / f"before_it{it:02d}.safetensors")
        shutil.copy2(new, lp.cur_schupf)
    return {"vs_current": r, "adopted": adopted}


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Rollout policy iteration for the play net")
    a = p.add_argument
    a("--iterations", type=int, default=3)
    a("--out-dir", default=str(REPO_ROOT / "rl" / "outputs" / "rollout_loop"))
    a("--init-policy", default="assets/bots/tichu_q_v10.safetensors")
    a("--mixed-episodes", type=int, default=2400, help="matches vs heuristics, fixed nets and league per iteration")
    a("--self-episodes", type=int, default=1000, help="self-play matches per iteration")
    a("--opponents", default="", help="heuristic specs for the mixed games, ';'-separated ('latest' = as written)")
    a("--opponent-nets", default="", help="fixed play nets to train and measure against, ';'-separated")
    a("--schupf-net", default=SCHUPF, help="the learner's schupf net in every game and duel ('' = heuristic)")
    a("--opponent-schupf-net", default=SCHUPF, help="schupf net of the --opponent-nets team ('' = heuristic)")
    a("--train-args", default="", help="extra rollout_train.py arguments")
    a("--rollout-rate", type=float, default=0.5)
    a("--gen-args", default="", help="extra headless arguments for every data run")
    a("--epsilon", type=float, default=0.02)
    a("--target-score", type=int, default=1000)
    a("--epochs", type=int, default=4)
    a("--lr", type=float, default=3e-4)
    a("--window", type=int, default=0, help="train on the last N iterations (0 = all)")
    a("--duel-deals", type=int, default=1000)
    a("--promote-z", type=float, default=2.0)
    a("--gate", choices=["best", "panel"], default="best")
    a("--schupf-episodes", type=int, default=0, help="schupf retrain after a promotion (0 = off)")
    a("--schupf-chunk", type=int, default=250)
    a("--schupf-extended", action=argparse.BooleanOptionalAction, default=True, help="learner scores extended passes")
    a("--opponent-schupf-extended", action=argparse.BooleanOptionalAction, default=True)
    a("--schupf-label-run", default="", help="store run with worker schupf labels: retrain every iteration")
    a("--schupf-label-rows", type=int, default=400_000, help="newest schupf label rows per retrain")
    a("--confirm-deals", type=int, default=1000, help="second duel on fresh deals before a promotion (0 = off)")
    a("--league", type=int, default=2, help="also play the K newest earlier best nets (0 = off)")
    a("--upload-run", default="", help="upload new data files to Supabase under this run name")
    a("--publish-run", default="", help="publish the nets + job.json for rl/data/data_worker.py under this run")
    a("--sync-run", default="", help="before training, download this store run's data files")
    a("--max-decisions", type=int, default=0, help="train on the newest files up to this many decisions (0 = all)")
    a("--shards", type=int, default=8, help="headless processes (8 suit an 8-core machine)")
    a("--seed", type=int, default=100_000)
    return p.parse_args()


def _setup(args: argparse.Namespace) -> Loop:
    out = Path(args.out_dir)
    _DUEL_CACHE.append(out / "duel_cache.json")
    for d in ("data", "nets", "pool"):
        (out / d).mkdir(parents=True, exist_ok=True)
    best = out / "best.safetensors"
    if not best.exists():
        shutil.copy2(args.init_policy, best)
    history_path = out / "history.json"
    cur_schupf = out / "schupf.safetensors"
    if args.schupf_net and not cur_schupf.exists():
        shutil.copy2(args.schupf_net, cur_schupf)
    if args.schupf_net:
        args.schupf_net = str(cur_schupf)
    own = [f"--schupf-net={args.schupf_net}", *_schupf_ext(args)] if args.schupf_net else []
    opp = [f"--opponent-schupf-net={args.opponent_schupf_net}"] if args.opponent_schupf_net else []
    if args.opponent_schupf_net and args.opponent_schupf_extended:
        opp.append("--opponent-schupf-extended")
    # The candidate and the best net duel with the same schupf.
    best_schupf = [f"--opponent-schupf-net={args.schupf_net}"] if args.schupf_net else []
    if args.schupf_net and args.schupf_extended:
        best_schupf.append("--opponent-schupf-extended")
    return Loop(
        args=args,
        out=out,
        best=best,
        cur_schupf=cur_schupf,
        history=json.loads(history_path.read_text()) if history_path.exists() else [],
        opponents=[o for o in args.opponents.split(";") if o],
        fixed_nets=[o for o in args.opponent_nets.split(";") if o],
        own_schupf=own,
        opp_schupf=opp,
        best_schupf=best_schupf,
    )


def _generate_data(lp: Loop, it: int, opponent_nets: list[str], common: list[str]) -> None:
    args = lp.args
    seed = args.seed + 10_000 * it
    per = max(1, args.mixed_episodes // (2 * max(1, len(lp.opponents) + len(opponent_nets))))
    runs = []  # (file, seed, episodes, extra args)
    for i, net in enumerate(opponent_nets):
        for swap in (False, True):
            extra = ["--mixed", f"--opponent-policy={net}", *lp.opp_schupf, *(["--swap-teams"] if swap else [])]
            runs.append((f"it{it:02d}_net{i}{'b' if swap else 'a'}.npz", seed + 2000 + 100 * i + int(swap), per, extra))
    for i, spec in enumerate(lp.opponents):
        for swap in (False, True):
            extra = ["--mixed", f"--opponent-heuristic={spec}", *(["--swap-teams"] if swap else [])]
            runs.append((f"it{it:02d}_mix{i}{'b' if swap else 'a'}.npz", seed + 100 * i + int(swap), per, extra))
    if args.self_episodes > 0:
        runs.append((f"it{it:02d}_self.npz", seed + 5000, args.self_episodes, []))
    for name, s, episodes, extra in runs:
        new = generate(lp.data_dir / name, seed=s, episodes=episodes, shards=args.shards, args=common + extra)
        if args.upload_run:
            upload(new, args.upload_run, lp.best)


def _train(lp: Loop, it: int) -> tuple[Path, list[Path]]:
    args = lp.args
    if args.sync_run:
        sync_data(args.sync_run, lp.data_dir)
    files = sorted(lp.data_dir.glob("*.npz"))
    if args.max_decisions > 0:
        files = data_window(files, args.max_decisions, args.upload_run)
    if args.window > 0:
        keep = {f"it{k:02d}" for k in range(it - args.window + 1, it + 1)}
        files = [f for f in files if f.name[:4] in keep]
    cand = lp.nets / f"it{it:02d}.safetensors"
    if cand.exists():
        print(f"   {cand.name} already trained", flush=True)
        return cand, files
    cmd = [
        sys.executable,
        "-m",
        "rl.play.rollout_train",
        "--jsonl=" + ",".join(str(f) for f in files),
        f"--init-from={lp.best}",
        f"--output={cand}",
        f"--epochs={args.epochs}",
        f"--lr={args.lr}",
        "--allow-worse",
        *shlex.split(args.train_args),
    ]
    res = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True, check=False)
    if res.returncode != 0:
        cand.unlink(missing_ok=True)
        raise RuntimeError(res.stdout + res.stderr)
    print("   " + res.stdout.strip().splitlines()[-1], flush=True)
    return cand, files


def _confirm(lp: Loop, it: int, cand: Path, vs_best: dict[str, Any], entry: dict[str, Any]) -> bool:
    """Duel again on fresh deals; promote on both duels pooled."""
    args = lp.args
    confirm = lp.duel(
        [f"--nn-policy={cand}", *lp.own_schupf],
        [f"--opponent-policy={lp.best}", *lp.best_schupf],
        deals=args.confirm_deals,
        seed=777_000 + 1000 * it,
    )
    entry["vs_best_confirm"] = confirm
    n1, n2 = args.duel_deals, args.confirm_deals
    pooled = (vs_best["win_rate"] * n1 + confirm["win_rate"] * n2) / (n1 + n2)
    pooled_se = ((vs_best["win_rate_se"] * n1) ** 2 + (confirm["win_rate_se"] * n2) ** 2) ** 0.5 / (n1 + n2)
    print(
        f"   confirm (fresh deals): {confirm['win_rate']:.1f}% ± {confirm['win_rate_se']:.1f}, "
        f"pooled {pooled:.1f}% ± {pooled_se:.1f}",
        flush=True,
    )
    return bool(confirm["win_rate"] > EVEN and pooled - EVEN > args.promote_z * pooled_se)


def _gate(lp: Loop, it: int, cand: Path, opponent_nets: list[str], entry: dict[str, Any]) -> bool:
    args = lp.args
    vs_best = lp.duel(
        [f"--nn-policy={cand}", *lp.own_schupf],
        [f"--opponent-policy={lp.best}", *lp.best_schupf],
        seed=4242 + it,
    )
    promoted = bool(vs_best["win_rate"] - EVEN > args.promote_z * vs_best["win_rate_se"])
    print(f"   vs best: {vs_best['win_rate']:.1f}% ± {vs_best['win_rate_se']:.1f}", flush=True)
    entry["vs_best"] = vs_best
    if args.gate == "panel":
        return panel_gate(lp, entry, cand, vs_best, opponent_nets)
    if promoted and args.confirm_deals > 0:
        return _confirm(lp, it, cand, vs_best, entry)
    return promoted


def _measure(lp: Loop, cand: Path, opponent_nets: list[str], entry: dict[str, Any]) -> None:
    """Duel the candidate against the heuristics and (without the panel gate) the opponent nets."""
    for spec in lp.opponents:
        r = lp.duel([f"--nn-policy={cand}", *lp.own_schupf], [f"--opponent-heuristic={spec}"], seed=PANEL_SEED)
        entry[f"vs_heuristic[{spec}]"] = r
        print(
            f"   vs heuristic [{spec}]: {r['win_rate']:.1f}% ± {r['win_rate_se']:.1f} margin {r['margin']:+.0f}",
            flush=True,
        )
    for net in opponent_nets if lp.args.gate != "panel" else []:
        r = lp.duel(
            [f"--nn-policy={cand}", *lp.own_schupf], [f"--opponent-policy={net}", *lp.opp_schupf], seed=PANEL_SEED
        )
        entry[f"vs_net[{Path(net).stem}]"] = r
        print(
            f"   vs {Path(net).stem}: {r['win_rate']:.1f}% ± {r['win_rate_se']:.1f} margin {r['margin']:+.0f}",
            flush=True,
        )


def _iteration(lp: Loop, it: int) -> None:
    args = lp.args
    t0 = time.time()
    print(f"\n=== iteration {it} ===\n1) rollout data from {lp.best}", flush=True)
    pool = sorted(lp.pool_dir.glob("it*.safetensors"))[-args.league :] if args.league > 0 else []
    opponent_nets = lp.fixed_nets + [str(x) for x in pool]
    if pool:
        print("   league: " + ", ".join(x.stem for x in pool), flush=True)
    common = [
        f"--target-score={args.target_score}",
        f"--rollout-rate={args.rollout_rate}",
        f"--epsilon={args.epsilon}",
        f"--nn-policy={lp.best}",
        *lp.own_schupf,
        *shlex.split(args.gen_args),
    ]
    if args.publish_run:
        publish_job(lp, it, opponent_nets, [a for a in common if not a.startswith(("--nn-policy=", "--schupf-net="))])
    _generate_data(lp, it, opponent_nets, common)
    print("2) train", flush=True)
    cand, files = _train(lp, it)
    print("3) duels", flush=True)
    entry: dict[str, Any] = {"iter": it, "vs_best": None, "data_files": len(files)}
    promoted = _gate(lp, it, cand, opponent_nets, entry)
    entry["promoted"] = promoted
    print(f"   -> {'PROMOTED' if promoted else 'rejected'}", flush=True)
    _measure(lp, cand, opponent_nets, entry)
    if args.schupf_net and (args.schupf_label_run or (promoted and args.schupf_episodes > 0)):
        entry["schupf"] = retrain_schupf(lp, it, cand if promoted else lp.best)
    if promoted:
        if args.league > 0:  # the net being replaced joins the league
            shutil.copy2(lp.best, lp.pool_dir / f"it{it:02d}.safetensors")
        shutil.copy2(cand, lp.best)
    entry["seconds"] = time.time() - t0
    lp.history.append(entry)
    (lp.out / "history.json").write_text(json.dumps(lp.history, indent=2))


def main() -> None:
    """Run the policy-iteration loop."""
    lp = _setup(_parse_args())
    start = 1 + max((h["iter"] for h in lp.history), default=0)
    for it in range(start, start + lp.args.iterations):
        _iteration(lp, it)
    print(f"\nbest policy: {lp.best}")


if __name__ == "__main__":
    main()
