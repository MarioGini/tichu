#!/usr/bin/env python3
"""Rollout-data worker for another machine: generates the iteration ``rollout_loop.py --publish-run`` published.

Every chunk is uploaded to the loop's data run (``--sync-run``); the job is refreshed before each chunk, so
the worker can be killed and restarted at any time. ``--mode=schupf`` writes exact schupf labels instead.
Needs the Supabase secret key (SUPABASE_SECRET_KEY).

  rl/.venv/bin/python -m rl.data.data_worker --worker=1 --hours=1.9
"""

from __future__ import annotations

import argparse
import json
import random
import time
from pathlib import Path
from typing import Any

from rl.common.headless_runner import REPO_ROOT, run_headless_sharded
from rl.data.training_data_store import download, upload_file
from rl.play.rollout_loop import STORAGE_ERRORS, generate, upload


def schupf_chunk(nets: Path, out: Path, args: argparse.Namespace, seed: int) -> None:
    """Write one chunk of exact schupf labels and upload it (kept on disk if the upload fails)."""
    t0 = time.time()
    run_headless_sharded(
        base_args=[
            "--format=bc-jsonl",
            "--skip-play-rows",
            "--schupf-rollout-rate=1",
            "--schupf-label-extended",
            "--schupf-candidates=20",
            "--epsilon=0",
            "--target-score=1000",
            f"--nn-policy={nets / 'best.safetensors'}",
            f"--schupf-net={nets / 'schupf_label.safetensors'}",
            "--schupf-extended",
        ],
        seed=seed,
        episodes=args.schupf_episodes,
        output_path=out,
        shards=args.shards,
    )
    with out.open(encoding="utf-8") as fh:
        rows = sum(1 for _ in fh)
    print(f"   {out.name}: {rows} schupf decisions ({time.time() - t0:.0f}s)", flush=True)
    try:
        upload_file(out, run=args.data_run, policy=nets / "best.safetensors")
        out.unlink()
    except STORAGE_ERRORS as e:
        print(f"   upload of {out.name} failed: {e}", flush=True)


def _tag(worker: int) -> str:
    return f"w{worker}x{int(time.time()) % 10**8:08d}"


def _random_seed(rng: random.SystemRandom) -> int:
    """Return a seed distinct from the loop's (100k + 10k * it + ...) and other workers'."""
    return rng.randrange(10**8, 2 * 10**9)


def play_chunk(args: argparse.Namespace, work: Path, job: dict[str, Any], cycle: int, rng: random.SystemRandom) -> None:
    """Generate and upload one rollout chunk (opponent nets in turn, then self-play)."""
    nets, data = work / "nets", work / "data"
    it = int(job["iteration"])
    kinds = [(i, swap) for i in range(len(job["opponents"])) for swap in (False, True)] + [None]
    kind = kinds[cycle % len(kinds)]
    common = [f"--nn-policy={nets / 'best.safetensors'}", *job["args"]]
    if job["schupf"]:
        common.append(f"--schupf-net={nets / job['schupf']}")
    if kind is None:
        out = data / f"it{it:02d}_{_tag(args.worker)}_self.npz"
        extra, episodes = [], args.self_episodes
    else:
        i, swap = kind
        out = data / f"it{it:02d}_{_tag(args.worker)}_net{i}{'b' if swap else 'a'}.npz"
        extra = ["--mixed", f"--opponent-policy={nets / job['opponents'][i]}"]
        if job["opponent_schupf"]:
            extra.append(f"--opponent-schupf-net={nets / job['opponent_schupf']}")
        if swap:
            extra.append("--swap-teams")
        episodes = args.mixed_episodes
    new = generate(out, seed=_random_seed(rng), episodes=episodes, shards=args.shards, args=common + extra)
    if upload(new, args.data_run, nets / "best.safetensors"):
        for f in (out, out.with_suffix(".games.jsonl.xz")):
            f.unlink(missing_ok=True)  # stored; the worker's disk stays small


def main() -> None:
    """Generate chunks until the time is up."""
    p = argparse.ArgumentParser(description=__doc__.split("\n\n", maxsplit=1)[0])
    p.add_argument("--worker", type=int, required=True, help="worker id (part of the file names)")
    p.add_argument("--job-run", default="v10_job", help="store run the loop publishes to")
    p.add_argument("--data-run", default="v10", help="store run the data goes to")
    p.add_argument("--hours", type=float, default=1.9, help="stop after this long (no new chunk is started)")
    p.add_argument("--mixed-episodes", type=int, default=100, help="matches per chunk against an opponent net")
    p.add_argument("--self-episodes", type=int, default=250, help="matches per self-play chunk")
    p.add_argument("--shards", type=int, default=4)
    p.add_argument("--work-dir", default=str(REPO_ROOT / "rl" / "outputs" / "worker"))
    p.add_argument("--mode", choices=["play", "schupf"], default="play")
    p.add_argument("--schupf-episodes", type=int, default=40, help="matches per schupf-label chunk")
    args = p.parse_args()
    work = Path(args.work_dir)
    (work / "data").mkdir(parents=True, exist_ok=True)
    rng = random.SystemRandom()
    deadline = time.time() + 3600 * args.hours
    cycle = 0
    while time.time() < deadline:
        download(args.job_run, work / "nets", refresh=True)
        job = json.loads((work / "nets" / "job.json").read_text())
        if args.mode == "schupf":
            out = work / "data" / f"it{int(job['iteration']):02d}_{_tag(args.worker)}_schupf.jsonl"
            schupf_chunk(work / "nets", out, args, _random_seed(rng))
            continue
        play_chunk(args, work, job, cycle, rng)
        cycle += 1


if __name__ == "__main__":
    main()
