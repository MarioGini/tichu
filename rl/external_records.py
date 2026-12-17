#!/usr/bin/env python3
"""Game records of our AI against an external bot (``tool/external``), kept in the training data store.

Every chunk plays ``--matches`` matches twice, once from each seating on the same deals (``--deal-seed``, as
``rl/duel.py``), and keeps only the replayable game records (``headless --format=records``: deal + every action of
every finished round, ``ais`` naming each seat's bot). A game the bridge abandons keeps the rounds it finished.

  rl/.venv/bin/python rl/external_records.py --out-dir=rl/outputs/tichubot --first=0 --last=9 \
      --upload-run=tichubot-v11

writes ``<out>/records/cNNNNN{a,b}.games.jsonl.xz`` (a: our AI on the even seats, b: on the odd ones) and uploads
them to Supabase Storage (``rl/training_data_store.py``, run ``--upload-run``). Value / belief rows come from them
later (``rl/value_data.py --records=...``); the external bot's decisions are its seats' actions.
Restart-safe: finished files are skipped, an upload of a stored file is a no-op.
"""

from __future__ import annotations

import argparse
import lzma
import os
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

from headless_runner import REPO_ROOT, headless_command_prefix
from training_data_store import upload_file

SEED_BASE = 7_000_000  # chunk c plays deal seed SEED_BASE + c
SEATINGS = {"a": [], "b": ["--swap-teams"]}


@dataclass(frozen=True)
class Matches:
    """What every chunk plays: our AI against the external bot."""

    ai: str
    opponent: str
    matches: int
    target_score: int


def play_seating(out: Path, chunk: int, seating: str, m: Matches) -> tuple[Path, int, int]:
    """Play one seating of ``chunk`` into ``out`` (xz); return the file, its rounds and the abandoned games."""
    path = out / f"c{chunk:05d}{seating}.games.jsonl.xz"
    if path.exists():
        return path, 0, 0
    seed = SEED_BASE + chunk
    cmd = [
        *headless_command_prefix(),
        f"--ai={m.ai}",
        f"--opponent-ai={m.opponent}",
        *SEATINGS[seating],
        f"--seed={seed}",
        f"--deal-seed={seed}",
        f"--episodes={m.matches}",
        f"--target-score={m.target_score}",
        "--format=records",
        "--output=/dev/stdout",
    ]
    # One core per bridge: the parallel chunks share the machine.
    env = {**os.environ, "OMP_NUM_THREADS": "1", "MKL_NUM_THREADS": "1"}
    result = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True, check=False, env=env)
    if result.returncode != 0:
        msg = f"chunk {chunk}{seating} failed\ncmd: {cmd}\nstderr:\n{result.stderr[-4000:]}"
        raise RuntimeError(msg)
    abandoned = sum(line.startswith("warning,episode_abandoned") for line in result.stderr.splitlines())
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(lzma.compress(result.stdout.encode(), preset=6))
    tmp.rename(path)
    return path, result.stdout.count("\n"), abandoned


def main() -> None:
    """Play the chunks, then upload them."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--out-dir", required=True)
    p.add_argument("--first", type=int, default=0, help="first chunk")
    p.add_argument("--last", type=int, required=True, help="last chunk (inclusive)")
    p.add_argument("--matches", type=int, default=20, help="matches per chunk and seating")
    p.add_argument("--target-score", type=int, default=1000)
    p.add_argument("--ai", default="v11", help="our AI (headless --ai)")
    p.add_argument("--opponent", default="tichubot", help="the external bot (headless --opponent-ai)")
    p.add_argument("--parallel", type=int, default=max(1, (os.cpu_count() or 2) // 2))
    p.add_argument("--upload-run", default="", help="training data store run to upload the records to")
    args = p.parse_args()

    out = Path(args.out_dir) / "records"
    out.mkdir(parents=True, exist_ok=True)
    m = Matches(ai=args.ai, opponent=args.opponent, matches=args.matches, target_score=args.target_score)
    jobs = [(c, s) for c in range(args.first, args.last + 1) for s in SEATINGS]
    t0 = time.monotonic()
    with ThreadPoolExecutor(max_workers=args.parallel) as pool:
        futures = [pool.submit(play_seating, out, c, s, m) for c, s in jobs]
        for f in futures:
            path, rounds, abandoned = f.result()
            print(f"{time.monotonic() - t0:7.0f} s  {path.name}: {rounds} rounds, {abandoned} abandoned", flush=True)
            if args.upload_run and not upload_file(path, run=args.upload_run):
                print(f"   {path.name}: already stored", flush=True)


if __name__ == "__main__":
    sys.exit(main())
