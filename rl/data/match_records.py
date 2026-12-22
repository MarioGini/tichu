#!/usr/bin/env python3
r"""Game records of whole AIs (``headless --ai``), external bots included, kept in the training data store.

Every chunk plays ``--matches`` matches and keeps only the replayable game records (``headless --format=records``:
deal + every action of every finished round, ``ais`` naming each seat's AI). Two different AIs play every chunk from
both seatings on the same deals (``--deal-seed``, as ``rl/eval/duel.py``); an AI against itself plays one seating.
A game an external bot's bridge abandons keeps the rounds it finished.

  rl/.venv/bin/python -m rl.data.match_records --out-dir=rl/outputs/mix --name=v12-tb --ai=v12 --opponent=tichubot \
      --last=99 --upload-run=mix-v1
  rl/.venv/bin/python -m rl.data.match_records --out-dir=rl/outputs/mix --name=tb-tb --ai=tichubot --opponent=tichubot \
      --last=99 --upload-run=mix-v1

writes ``<out>/records/<name>_cNNNNN{a,b}.games.jsonl.xz`` (a: ``--ai`` on the even seats, b: on the odd ones) and
uploads each file once written (``rl/data/training_data_store.py``, run ``--upload-run``). Value / belief rows come from
them later (``rl/value/value_data.py --records=...``). Restart-safe: finished files are skipped, an upload of a stored
file is a no-op; ``--hours`` starts no chunk after that time, so a run stops between chunks.

Records are stored as JSON lines under ``xz -9e``: about 115 bytes per round. A binary encoding of the same records
saves only ~17 % more and no tool reads it; many small files cost ~40 % (``--matches`` of 100 or more).
"""

from __future__ import annotations

import argparse
import lzma
import os
import subprocess
import sys
import time
import zlib
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

from rl.common.headless_runner import REPO_ROOT, headless_command_prefix
from rl.data.training_data_store import upload_file

XZ_PRESET = 9 | lzma.PRESET_EXTREME
SEATINGS = {"a": [], "b": ["--swap-teams"]}


@dataclass(frozen=True)
class Matches:
    """What every chunk plays."""

    name: str
    ai: str
    opponent: str
    matches: int
    target_score: int
    seed_base: int
    deadline: float  # time.monotonic() after which no chunk starts


def play_seating(out: Path, chunk: int, seating: str, m: Matches) -> tuple[Path, int, int] | None:
    """Play one seating of ``chunk`` into ``out``; return the file, its rounds and the abandoned games (None: late)."""
    path = out / f"{m.name}_c{chunk:05d}{seating}.games.jsonl.xz"
    if path.exists():
        return path, 0, 0
    if time.monotonic() > m.deadline:
        return None
    seed = m.seed_base + chunk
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
        msg = f"{path.name} failed\ncmd: {cmd}\nstderr:\n{result.stderr[-4000:]}"
        raise RuntimeError(msg)
    abandoned = sum(line.startswith("warning,episode_abandoned") for line in result.stderr.splitlines())
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(lzma.compress(result.stdout.encode(), preset=XZ_PRESET))
    tmp.rename(path)
    return path, result.stdout.count("\n"), abandoned


def main() -> None:
    """Play the chunks, uploading each file once written."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--out-dir", required=True)
    p.add_argument("--name", required=True, help="file name prefix of this pairing")
    p.add_argument("--ai", default="v12", help="headless --ai")
    p.add_argument("--opponent", default="tichubot", help="headless --opponent-ai")
    p.add_argument("--first", type=int, default=0, help="first chunk")
    p.add_argument("--last", type=int, required=True, help="last chunk (inclusive)")
    p.add_argument("--matches", type=int, default=100, help="matches per chunk and seating")
    p.add_argument("--target-score", type=int, default=1000)
    p.add_argument("--seed-base", type=int, default=-1, help="chunk c plays deal seed base + c (default: from --name)")
    p.add_argument("--parallel", type=int, default=max(1, (os.cpu_count() or 2) // 2))
    p.add_argument("--hours", type=float, default=0, help="start no chunk after this many hours (0: no limit)")
    p.add_argument("--upload-run", default="", help="training data store run to upload the records to")
    args = p.parse_args()

    out = Path(args.out_dir) / "records"
    out.mkdir(parents=True, exist_ok=True)
    t0 = time.monotonic()
    m = Matches(
        name=args.name,
        ai=args.ai,
        opponent=args.opponent,
        matches=args.matches,
        target_score=args.target_score,
        seed_base=args.seed_base if args.seed_base >= 0 else zlib.crc32(args.name.encode()) % 1000 * 1_000_000,
        deadline=t0 + args.hours * 3600 if args.hours > 0 else float("inf"),
    )
    seatings = ["a"] if args.ai == args.opponent else list(SEATINGS)
    jobs = [(c, s) for c in range(args.first, args.last + 1) for s in seatings]
    with ThreadPoolExecutor(max_workers=args.parallel) as pool:
        futures = [pool.submit(play_seating, out, c, s, m) for c, s in jobs]
        for f in futures:
            done = f.result()
            if done is None:
                continue
            path, rounds, abandoned = done
            print(f"{time.monotonic() - t0:7.0f} s  {path.name}: {rounds} rounds, {abandoned} abandoned", flush=True)
            if args.upload_run and not upload_file(path, run=args.upload_run):
                print(f"   {path.name}: already stored", flush=True)


if __name__ == "__main__":
    sys.exit(main())
