#!/usr/bin/env python3
r"""Train the Tichu and Grand Tichu call actors to call as another bot did (Dart ``TichuCallActor``).

``build/bin/ppo_rows`` replays recorded games (``rl/data/match_records.py``; the store's run ``mix-v1`` has TichuBot's)
into its call decisions. Each actor starts as the heuristic (:meth:`CallActor.fresh`) and learns the recorded answers
by cross-entropy. PPO can go on from the result (``ppo_loop --init-call-actor``, ``--init-grand-actor``).

  dart compile exe lib/headless/ppo_rows_from_records.dart -o build/bin/ppo_rows
  rl/.venv/bin/python -m rl.schupf_calls.call_clone --records='rl/outputs/mix/records/tb-tb*.games.jsonl.xz' \
      --out-dir=rl/outputs/call_clone --compare-tichu=assets/bots/tichu_call_v12.safetensors \
      --compare-grand=assets/bots/tichu_grand_v12.safetensors
"""

from __future__ import annotations

import argparse
import lzma
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import cast

import torch
from torch.nn import functional

from rl.common.qnet import select_device
from rl.common.training import Objective, Schedule, expand, fit, permute_suit_blocks, random_suit_perms
from rl.play.call_actor import CallActor, call_inputs, load_call_actor, save_call_actor
from rl.play.play_net import SUITED_BLOCKS
from rl.play.ppo_data import CALL, GRAND, load
from rl.play.ppo_loop import PPO_ROWS
from rl.schema import ACTION_OFFSET

EVAL_CHUNK = 65536
# The card bitmaps of the call features: hand, played, then the cards received from left, partner and right.
BITMAPS = (*SUITED_BLOCKS, *(ACTION_OFFSET + k * 56 for k in range(3)))
MIN_FILES = 2  # one trains, one is held out


@dataclass
class Calls:
    """Decisions of one kind of call."""

    x: torch.Tensor  # (N, CALL_FEATURE_COUNT) float16 call features
    margin: torch.Tensor  # (N,) the heuristic's margin
    called: torch.Tensor  # (N,) float, 1: called

    def logits(self, actor: CallActor, idx: torch.Tensor, *, augment: bool = False) -> torch.Tensor:
        """Return ``actor``'s logits of the decisions ``idx`` (``augment``: their suits relabelled at random)."""
        x = self.x[idx].float()
        if augment:
            x = permute_suit_blocks(x, random_suit_perms(len(x), x.device), BITMAPS)
        return cast("torch.Tensor", actor(x, self.margin[idx]))


def read_calls(path: Path, ai: str) -> dict[int, Calls]:
    """Replay one records file; return ``ai``'s Tichu and Grand Tichu decisions."""
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp, "rows.bin")
        with out.open("wb") as f:
            subprocess.run(
                [str(PPO_ROWS), f"--ai={ai}", "--calls-only"],
                input=lzma.decompress(path.read_bytes()),
                stdout=f,
                stderr=subprocess.DEVNULL,
                check=True,
            )
        rows = load([out])
    calls = {}
    for kind in (CALL, GRAND):
        at = rows.calls_of(kind)
        x, margin = call_inputs(rows, at)
        calls[kind] = Calls(x.half(), margin, rows.chosen[rows.call_rows[at]].float())
    return calls


def join(parts: list[Calls], device: torch.device) -> Calls:
    """Join the decisions of several files."""
    return Calls(
        torch.cat([p.x for p in parts]).to(device),
        torch.cat([p.margin for p in parts]).to(device),
        torch.cat([p.called for p in parts]).to(device),
    )


@torch.no_grad()
def score(actor: CallActor, calls: Calls) -> tuple[float, str]:
    """Return the mean cross-entropy of the recorded answers, and a line about how the greedy actor calls."""
    index = torch.arange(len(calls.called), device=calls.called.device)
    z = torch.cat([calls.logits(actor, idx) for idx in index.split(EVAL_CHUNK)])
    nll = float(functional.binary_cross_entropy_with_logits(z, calls.called))
    ours, theirs = z > 0, calls.called > 0
    both = float((ours & theirs).sum())
    same, rate, recorded = (float(v.float().mean()) for v in (ours == theirs, ours, theirs))
    right, made = (both / max(float(v.sum()), 1) for v in (ours, theirs))
    return nll, (
        f"nll {nll:.4f}, same answer {same:.2%}, calls {rate:.2%} (recorded {recorded:.2%}), "
        f"of its calls recorded too {right:.1%}, of the recorded ones made {made:.1%}"
    )


def train(name: str, tr: Calls, va: Calls, args: argparse.Namespace, compare: str) -> None:
    """Train and write one actor."""
    device = tr.x.device
    print(f"[{name}] {len(tr.called)} train / {len(va.called)} held-out decisions", flush=True)
    actor = CallActor.fresh().to(device)
    print(f"  the heuristic: {score(actor, va)[1]}", flush=True)
    if compare:
        print(f"  {compare}: {score(load_call_actor(Path(compare)).to(device), va)[1]}", flush=True)
    t0 = time.time()

    def evaluate(model: CallActor, epoch: int) -> float:
        nll, line = score(model, va)
        print(f"  epoch {epoch + 1}: {line} [{time.time() - t0:.0f}s]", flush=True)
        return nll

    output = Path(args.out_dir) / f"{name}_actor.safetensors"
    fit(
        actor,
        torch.arange(len(tr.called), device=device),
        Schedule(epochs=args.epochs, batch=args.batch, lr=args.lr),
        Objective(
            loss=lambda idx: functional.binary_cross_entropy_with_logits(
                tr.logits(actor, idx, augment=True), tr.called[idx]
            ),
            evaluate=evaluate,
            on_best=lambda model: save_call_actor(model, output),
        ),
    )
    print(f"  saved {output}", flush=True)


def main() -> None:
    """Read the calls and train both actors."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--records", required=True, help="glob of recorded games (*.games.jsonl.xz)")
    p.add_argument("--ai", default="tichubot", help="learn from the seats with this AI spec")
    p.add_argument("--out-dir", required=True)
    p.add_argument("--compare-tichu", default="", help="also score this Tichu call actor on the held-out decisions")
    p.add_argument("--compare-grand", default="", help="also score this Grand Tichu call actor")
    p.add_argument("--max-files", type=int, default=1000, help="records files read (about 1.1 KB of memory a decision)")
    p.add_argument("--val-files", type=int, default=20, help="files held out (whole files: whole matches)")
    p.add_argument("--epochs", type=int, default=30)
    p.add_argument("--batch", type=int, default=2048)
    p.add_argument("--lr", type=float, default=1e-3)
    p.add_argument("--shards", type=int, default=4, help="files replayed at once")
    p.add_argument("--seed", type=int, default=0)
    args = p.parse_args()
    if not PPO_ROWS.exists():
        p.error(f"{PPO_ROWS} missing: dart compile exe lib/headless/ppo_rows_from_records.dart -o {PPO_ROWS}")
    files = expand(args.records)[: args.max_files]
    if len(files) < MIN_FILES:
        p.error(f"--records needs at least {MIN_FILES} files (one is held out)")
    device = select_device()
    torch.manual_seed(args.seed)
    with ThreadPoolExecutor(max_workers=args.shards) as pool:
        parts = list(pool.map(lambda f: read_calls(f, args.ai), files))
    n_val = min(args.val_files, len(files) - 1)
    for name, kind, compare in (("tichu", CALL, args.compare_tichu), ("grand", GRAND, args.compare_grand)):
        mine = [x[kind] for x in parts]
        train(name, join(mine[n_val:], device), join(mine[:n_val], device), args, compare)


if __name__ == "__main__":
    main()
