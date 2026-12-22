#!/usr/bin/env python3
r"""Training rows for the value net (``value_train.py``) and the belief net (``belief_train.py``).

  s (N, state) float16   h (N, 56) int8: -1 = mine / played, 0 left, 1 partner, 2 right
  y (N, 2) float32       round points of the decider's team, of the other team
  f (N,) int8            first out: 0 self, 1 left, 2 partner, 3 right
  d (N,) int8            double victory: 0 us, 1 them, 2 neither
  v (N,) float32         the value net's label: our minus their round points
                         without the Tichu / Grand Tichu bonuses
  k (N,) int8            the decider's team (0 = even seats)
  l (N,) int8            who finished last, relative to the decider (0 self,
                         1 left, 2 partner, 3 right); -1 for a double victory
  e (N,) int8            1 on a round's last row (rows of a round are
                         contiguous and in game order: TD-lambda bootstraps
                         each row from the next)

Replayed records add (``value_rows``):

  c (N, 56) int8         per card slot the team that scored it: 1 the
                         decider's, 0 the other, -1 none (a double victory,
                         or the Dog)
  m (N, 8) int8          per hand (me, left, partner, right): fewest plays
                         that empty it, singles among them
  t (N, 56) int8         (--moves) per card slot the move that played it, -1 none
  q (N, 128, 7) int8     (--moves) the round's moves (Dart ``encodeMoves``), -1 after the last
  a (N,) float32         (--playouts) mean call-free difference of noisy
                         playouts from the row's position (averaged label)

From self-play, or (much cheaper) by replaying recorded games with ``build/bin/value_rows``:

  rl/.venv/bin/python -m rl.value.value_data --out-dir=rl/outputs/value --seed=1 --episodes=200 --shards=4 --args="..."
  rl/.venv/bin/python -m rl.value.value_data --out-dir=rl/outputs/value_rec \
      --records='rl/outputs/records/*.games.jsonl.xz'
"""

from __future__ import annotations

import argparse
import json
import lzma
import multiprocessing as mp
import os
import random
import shlex
import subprocess
from pathlib import Path
from typing import TYPE_CHECKING, Any

import numpy as np

from rl.common.headless_runner import headless_command_prefix
from rl.common.training import expand
from rl.schema import pad_state

if TYPE_CHECKING:
    from collections.abc import Mapping

CARDS = 56
MOVE_FIELDS = 7  # Dart moveFieldCount
COLUMNS = "shyfdvkel"


NO_DOUBLE = 2  # double victory: 0 ours, 1 theirs, 2 none


def labels(end: dict[str, Any], team: int, seat: int) -> tuple[list[float], int, int, float, int]:
    """Return (points us / them, first out and double victory, difference without calls, last out) for ``seat``."""
    one, two = float(end["team_one_round"]), float(end["team_two_round"])
    y = [one, two] if team == 0 else [two, one]
    seats = end["finish_seats"]
    first = (int(seats[0]) - seat) % 4 if seats else 0
    teams = end["finish_teams"]
    double = (0 if teams[0] == team else 1) if len(teams) > 1 and teams[0] == teams[1] else NO_DOUBLE
    # Each call is listed as its team, its kind, whether it succeeded and the seat.
    bonus = [0.0, 0.0]
    for call_team, kind, ok, *_ in end.get("calls", ()):
        size = 200.0 if kind == "grandTichu" else 100.0
        bonus[0 if int(call_team) == team else 1] += size if ok else -size
    last = -1 if double != NO_DOUBLE else (next(x for x in range(4) if x not in seats[:3]) - seat) % 4
    return y, first, double, (y[0] - bonus[0]) - (y[1] - bonus[1]), last


def _save(out: Path, s: np.ndarray, cols: Mapping[str, list[Any] | np.ndarray]) -> None:
    tmp = out.with_suffix(".tmp.npz")
    types: dict[str, type[np.generic]] = {
        **dict.fromkeys("hfdkelcmtq", np.int8),
        **dict.fromkeys("yva", np.float32),
        "o": np.float16,
    }
    # Optional columns (o, c, m, t, q, a) are written only when the rows have them.
    arrays: dict[str, Any] = {k: np.asarray(cols[k], dtype) for k, dtype in types.items() if len(cols.get(k, ())) > 0}
    np.savez_compressed(tmp, s=pad_state(s), **arrays)
    tmp.rename(out)


def stream(cmd: list[str], out: Path, rate: float, seed: int) -> int:
    """Keep a ``rate`` sample of the play decisions of a headless run; return the row count."""
    rng = random.Random(seed)
    cols: dict[str, list[Any]] = {k: [] for k in COLUMNS}
    pending: list[tuple[np.ndarray, np.ndarray, int, int]] = []
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1 << 20) as p:
        for line in p.stdout or ():
            if '"round_end"' in line:
                end = json.loads(line)
                for i, (s, h, team, seat) in enumerate(pending):
                    y, f, d, v, lo = labels(end, team, seat)
                    last = int(i == len(pending) - 1)
                    for k, x in zip(COLUMNS, (s, h, y, f, d, v, team, last, lo), strict=True):
                        cols[k].append(x)
                pending = []
                continue
            if '"legal_play_chosen_index"' not in line or rng.random() >= rate:
                continue
            r = json.loads(line)
            h = np.full(CARDS, -1, np.int8)
            for holder, hand in enumerate(r["oracle"]):
                h[hand] = holder
            pending.append((np.asarray(r["state_features"], np.float16), h, r["team"], r["seat"]))
    if cols["s"]:
        _save(out, np.stack(cols["s"]), cols)
    return len(cols["s"])


def row_dtype(header: dict[str, int]) -> np.dtype:
    """Return the packed little-endian row of ``build/bin/value_rows`` (header: state width, view columns, playouts)."""
    fields: list[tuple[str, str] | tuple[str, str, tuple[int, ...]]] = [
        ("s", "<f8", (header["s"],)),
        ("h", "i1", (CARDS,)),
        ("y", "<i4", (2,)),
        *((k, "i1") for k in "fdkel"),
        ("v", "<i4"),
        ("c", "i1", (CARDS,)),
        ("m", "i1", (8,)),
        *([("o", "<f8", (header["o"],))] if header["o"] else []),
        *([("t", "i1", (CARDS,)), ("q", "i1", (header["q"] // MOVE_FIELDS, MOVE_FIELDS))] if header["q"] else []),
        *([("a", "<f8")] if header["a"] else []),
    ]
    return np.dtype(fields)


def from_records(src: Path, out: Path, rate: float, seed: int, extra: tuple[str, ...] = ()) -> int:
    """Write the rows of one records file, replayed by ``build/bin/value_rows``; return the row count."""
    if out.exists():
        return 0
    binary = os.environ.get("TICHU_VALUE_ROWS", "build/bin/value_rows")
    data = lzma.decompress(src.read_bytes()) if src.suffix == ".xz" else src.read_bytes()
    command = [binary, f"--rate={rate}", f"--seed={seed}", *extra]
    p = subprocess.run(command, input=data, capture_output=True, check=True)
    head, _, body = p.stdout.partition(b"\n")
    rows = np.frombuffer(body, dtype=row_dtype(json.loads(head)))
    if rows.size == 0:
        return 0
    keys = [k for k in rows.dtype.names or () if k != "s"]
    _save(out, rows["s"].astype(np.float16), {k: rows[k] for k in keys})
    return int(rows.size)


def main() -> None:
    """Write the row files."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--out-dir", required=True)
    p.add_argument("--episodes", type=int, default=200, help="matches per shard")
    p.add_argument("--shards", type=int, default=2)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--rate", type=float, default=0.2, help="share of play decisions kept")
    p.add_argument("--args", default="")
    p.add_argument("--records", default="", help="glob of recorded games to replay instead of self-play")
    p.add_argument("--end-cards", type=int, default=0, help="records: turns with at most this many cards left ...")
    p.add_argument("--end-rate", type=float, default=0.0, help="... are kept at this rate instead")
    p.add_argument("--views", action="store_true", help="records: add the other players' views (column o)")
    p.add_argument("--moves", action="store_true", help="records: add the round's moves (columns t, q)")
    p.add_argument("--playouts", type=int, default=0, help="records: noisy playouts per row, averaged label (column a)")
    p.add_argument("--noise", type=float, default=0.02, help="records: random-play rate in those playouts")
    p.add_argument("--net", default="", help="records: play net of the playout bots")
    args = p.parse_args()
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    if args.records:
        files = expand(args.records)
        extra = (
            *([f"--end-cards={args.end_cards}", f"--end-rate={args.end_rate}"] if args.end_cards else []),
            *(["--views"] if args.views else []),
            *(["--moves"] if args.moves else []),
            *([f"--playouts={args.playouts}", f"--noise={args.noise}", f"--net={args.net}"] if args.playouts else []),
        )
        jobs = [
            (f, out / (f.name.split(".games")[0] + ".npz"), args.rate, args.seed * 100003 + i, extra)
            for i, f in enumerate(files)
        ]
        with mp.Pool(args.shards) as pool:
            n = pool.starmap(from_records, jobs)
        print(f"{sum(n)} positions from {len(files)} records files written to {out}")
        return
    binary = headless_command_prefix()
    jobs = []
    for k in range(args.shards):
        seed = args.seed * 1000 + k
        cmd = [*binary, f"--seed={seed}", f"--episodes={args.episodes}", "--format=bc-jsonl", "--output=/dev/stdout"]
        jobs.append(([*cmd, *shlex.split(args.args)], out / f"v{args.seed:04d}_{k}.npz", args.rate, seed))
    with mp.Pool(args.shards) as pool:
        n = pool.starmap(stream, jobs)
    print(f"{sum(n)} positions written to {out}")


if __name__ == "__main__":
    main()
