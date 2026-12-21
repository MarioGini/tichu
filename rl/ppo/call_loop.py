#!/usr/bin/env python3
r"""Learn the Tichu and Grand Tichu calls under the play that ships, against a panel of opponents.

``ppo_loop`` learns the calls in self-play, with the sampled play net and no search: they fit that play and an
opponent that defends as it does. This loop keeps the play fixed (a whole AI, ``--ai``: nets, search, schupf)
and learns only its call actors (:mod:`rl.ppo.call_actor`), from matches against several opponents.

Each chunk:

1. **Matches.** For every ``--opponent SHARE:SPEC`` (``self``: the learner on both sides), that share of
   ``--chunk-matches``, half from each seating: ``headless --ai=LEARNER --opponent-ai=SPEC --sample-calls``, where
   LEARNER is ``--ai`` with the current call actors (``tichu-actor=``, ``grand-actor=``), which draw their calls.
2. **Rows.** ``build/bin/ppo_rows --ai=LEARNER`` replays the records: the learner's seats only.
3. **Update.** :func:`rl.ppo.ppo_train.update` with no actor epochs: PPO epochs of the call actors, from the
   advantages of the critic (which sees every hand and also learns, so its first-out chances are those against
   this panel), then a pass of the critic. ``--lam=1`` (the default) takes the call's return from the round's
   end alone, not from a critic that may still be self-play's.

Every ``--eval-every`` chunks the greedy calls duel each ``--eval`` opponent (``self``: ``--ai`` with the
heuristic's calls, the direct comparison). The state is in ``--out-dir/state.pt``; a stopped loop goes on.

  dart compile exe lib/headless/headless.dart -o build/bin/headless
  dart compile exe lib/headless/ppo_rows_from_records.dart -o build/bin/ppo_rows
  rl/.venv/bin/python -m rl.ppo.call_loop --out-dir=rl/outputs/calls1 --chunks=40 \
      --opponent=0.5:tichubot --opponent=0.25:dave-orr --opponent=0.25:self
"""

from __future__ import annotations

import argparse
import json
import lzma
import shutil
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict
from pathlib import Path
from typing import TextIO

import torch

from rl.common.headless_runner import run_headless_sharded
from rl.common.qnet import load_qnetwork_from_safetensors, select_device
from rl.eval.duel import duel
from rl.ppo.call_actor import CallActor, load_call_actor, save_call_actor
from rl.ppo.critic import load_critic, save_critic
from rl.ppo.match_value import round_results, win_table
from rl.ppo.ppo_data import CALL, GRAND, load
from rl.ppo.ppo_loop import PPO_ROWS
from rl.ppo.ppo_train import Learner, PpoConfig, update

BOTS = "assets/bots"
DEFAULT_AI = f"v11:net={BOTS}/tichu_q_ppo2.safetensors,prior=z,pw=8"
SELF = "self"
EPISODES = 1_000_000  # episode offset of each part of a chunk (opponent, seating): every match keeps its number
EVAL_SEED = 27_183  # plus the chunk: fresh deals every time


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a = p.add_argument
    a("--out-dir", required=True)
    a("--ai", default=DEFAULT_AI, help="the whole AI whose calls learn (headless --ai, without call actors)")
    a("--play-net", default=f"{BOTS}/tichu_q_ppo2.safetensors", help="the play net of --ai (rows' log-probs only)")
    a("--critic", default=f"{BOTS}/tichu_critic_ppo2.safetensors", help="value transformer to start from")
    a("--tichu", action=argparse.BooleanOptionalAction, default=True, help="learn the Tichu calls")
    a("--grand", action=argparse.BooleanOptionalAction, default=True, help="learn the Grand Tichu calls")
    a("--init-call-actor", default=None, help="Tichu call actor to start from (default: the heuristic's calls)")
    a("--init-grand-actor", default=None, help="Grand Tichu actor to start from (default: the heuristic's calls)")
    a("--opponent", action="append", default=None, help="SHARE:SPEC, repeatable (SPEC self: the learner)")
    a("--chunks", type=int, default=10, help="chunks to run in this call")
    a("--chunk-matches", type=int, default=300, help="matches per chunk over all opponents")
    a("--target-score", type=int, default=1000)
    a("--reward", choices=("points", "match"), default="match", help="the round's points, or the match won")
    a("--lam", type=float, default=1.0, help="lambda of the returns (1: the round's end alone)")
    a("--clip", type=float, default=0.2)
    a("--call-lr", type=float, default=3e-4)
    a("--call-epochs", type=int, default=4)
    a("--critic-lr", type=float, default=3e-5)
    a("--critic-fraction", type=float, default=0.25, help="share of each chunk the critic trains on")
    a("--eval", action="append", default=None, help="opponents of the greedy duels (default: every --opponent)")
    a("--eval-every", type=int, default=5, help="duel every N chunks (0 = never)")
    a("--eval-deals", type=int, default=200)
    a("--shards", type=int, default=0, help="headless processes (0: one per core but one)")
    a("--seed", type=int, default=1)
    args = p.parse_args()
    args.opponent = args.opponent or ["0.5:tichubot", "0.25:dave-orr", "0.25:self"]
    if not (args.tichu or args.grand):
        p.error("nothing to learn: --no-tichu and --no-grand")
    if "tichu-actor=" in args.ai or "grand-actor=" in args.ai:
        p.error("--ai must not name call actors: the loop adds its own")
    return args


def opponents(args: argparse.Namespace) -> list[tuple[float, str]]:
    """Return ``--opponent`` as (share, spec) pairs; the shares need not sum to 1."""
    out: list[tuple[float, str]] = []
    for item in args.opponent:
        share, _, spec = str(item).partition(":")
        if not spec:
            msg = f"--opponent={item}: expected SHARE:SPEC"
            raise SystemExit(msg)
        out.append((float(share), spec))
    return out


def with_actors(ai: str, paths: dict[str, Path]) -> str:
    """Return the spec ``ai`` with the call actors at ``paths`` (keys ``tichu-actor``, ``grand-actor``)."""
    options = ",".join(f"{key}={path}" for key, path in paths.items())
    return f"{ai}{',' if ':' in ai else ':'}{options}"


def actor_paths(args: argparse.Namespace, folder: Path, suffix: str = "") -> dict[str, Path]:
    """Return where the learned call actors are in ``folder`` (``suffix``: a chunk's snapshot)."""
    paths = {}
    if args.tichu:
        paths["tichu-actor"] = folder / f"call_actor{suffix}.safetensors"
    if args.grand:
        paths["grand-actor"] = folder / f"grand_actor{suffix}.safetensors"
    return paths


def _append(part: Path, dst: TextIO, offset: int) -> None:
    """Append the records of ``part`` to ``dst`` with their episodes moved by ``offset``, then delete ``part``."""
    with part.open(encoding="utf-8") as src:
        for line in src:
            if line.strip():
                row = json.loads(line)
                row["episode"] += offset
                dst.write(json.dumps(row, separators=(",", ":")) + "\n")
    part.unlink()


def _play(args: argparse.Namespace, learner_ai: str, chunk: int, records: Path) -> dict[str, int]:
    """Play the chunk's matches into ``records``; return the matches per opponent."""
    panel = opponents(args)
    total = sum(share for share, _ in panel)
    seed = args.seed * 1_000_003 + chunk * 7919
    played: dict[str, int] = {}
    parts = [(spec, seating) for _, spec in panel for seating in ([], ["--swap-teams"])]
    with records.open("w", encoding="utf-8") as dst:
        for part_no, (spec, seating) in enumerate(parts):
            share = next(sh for sh, sp in panel if sp == spec)
            per_side = max(1, round(args.chunk_matches * share / total / 2))
            played[spec] = 2 * per_side
            part = records.with_suffix(f".part{part_no}")
            run_headless_sharded(
                base_args=[
                    "--format=records",
                    "--mixed",
                    f"--target-score={args.target_score}",
                    f"--ai={learner_ai}",
                    f"--opponent-ai={learner_ai if spec == SELF else spec}",
                    "--sample-calls",
                    *seating,
                ],
                seed=seed + 101 * part_no,
                episodes=per_side,
                output_path=part,
                shards=args.shards or None,
            )
            _append(part, dst, EPISODES * part_no)
    return played


def replay_rows(records: Path, rows: Path, learner_ai: str, shards: int) -> list[Path]:
    """Replay ``records`` into ``shards`` rows files of the learner's seats, whole matches in each."""
    parts: list[list[bytes]] = [[] for _ in range(shards)]
    with records.open("rb") as src:
        for line in src:
            if line.strip():
                parts[json.loads(line)["episode"] % shards].append(line)

    def replay(shard: int) -> Path:
        out = rows.with_suffix(f".{shard:02d}.bin")
        with out.open("wb") as dst:
            res = subprocess.run(
                [str(PPO_ROWS), f"--ai={learner_ai}"],
                input=b"".join(parts[shard]),
                stdout=dst,
                stderr=subprocess.PIPE,
                check=False,
            )
        if res.returncode != 0:
            msg = f"ppo_rows failed: {res.stderr.decode()}"
            raise RuntimeError(msg)
        print(f"   {res.stderr.decode().strip()}", flush=True)
        return out

    with ThreadPoolExecutor(max_workers=shards) as pool:
        return list(pool.map(replay, range(shards)))


def _setup(args: argparse.Namespace, out: Path) -> tuple[Learner, int]:
    """Return the learner (resumed from ``out/state.pt`` when there) and the first chunk to run."""
    device = select_device()
    critic, scale = load_critic(Path(args.critic))
    critic.to(device)
    actor = load_qnetwork_from_safetensors(Path(args.play_net), device)
    learner = Learner(
        actor=actor,
        # The play is fixed: no actor epochs run, the optimizer only fills the slot.
        actor_opt=torch.optim.Adam(actor.parameters(), lr=0.0),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=args.critic_lr),
        scale=scale,
    )
    if args.tichu:
        call = load_call_actor(Path(args.init_call_actor)) if args.init_call_actor else CallActor.fresh()
        learner.call_actor = call.to(device)
        learner.call_opt = torch.optim.Adam(call.parameters(), lr=args.call_lr)
    if args.grand:
        grand = load_call_actor(Path(args.init_grand_actor)) if args.init_grand_actor else CallActor.fresh()
        learner.grand_actor = grand.to(device)
        learner.grand_opt = torch.optim.Adam(grand.parameters(), lr=args.call_lr)
    start = 0
    state_path = out / "state.pt"
    if state_path.exists():
        state = torch.load(state_path, map_location=device, weights_only=False)
        for name in _state_names(learner):
            getattr(learner, name).load_state_dict(state[name])
        start = int(state["chunk"]) + 1
        print(f"resuming after chunk {start - 1}", flush=True)
    learner.actor.eval()
    learner.critic.eval()
    return learner, start


def _state_names(learner: Learner) -> tuple[str, ...]:
    calls = ("call_actor", "call_opt") if learner.call_actor is not None else ()
    grand = ("grand_actor", "grand_opt") if learner.grand_actor is not None else ()
    return ("critic", "critic_opt", *calls, *grand)


def _export(learner: Learner, args: argparse.Namespace, out: Path) -> None:
    """Write the call actors for Dart."""
    paths = actor_paths(args, out)
    if learner.call_actor is not None:
        save_call_actor(learner.call_actor, paths["tichu-actor"])
    if learner.grand_actor is not None:
        save_call_actor(learner.grand_actor, paths["grand-actor"])


def _save(learner: Learner, out: Path, chunk: int, args: argparse.Namespace) -> None:
    state = {name: getattr(learner, name).state_dict() for name in _state_names(learner)}
    tmp = out / "state.tmp"
    torch.save({**state, "chunk": chunk, "args": vars(args)}, tmp)
    tmp.replace(out / "state.pt")
    save_critic(learner.critic, learner.scale, out / "critic.safetensors")


def _chunk(args: argparse.Namespace, learner: Learner, out: Path, chunk: int) -> dict[str, object]:
    """Play, replay and learn one chunk; return its log entry."""
    cfg = PpoConfig(
        lam=args.lam,
        clip=args.clip,
        entropy=0.0,
        epochs=0,
        critic_fraction=args.critic_fraction,
        call_epochs=args.call_epochs,
    )
    t0 = time.time()
    _export(learner, args, out)
    learner_ai = with_actors(args.ai, actor_paths(args, out))
    records = out / "records" / f"c{chunk:05d}.games.jsonl"
    records.parent.mkdir(parents=True, exist_ok=True)
    played = _play(args, learner_ai, chunk, records)
    t1 = time.time()
    rows = out / "rows" / f"c{chunk:05d}.bin"
    rows.parent.mkdir(exist_ok=True)
    rows_paths = replay_rows(records, rows, learner_ai, max(1, args.shards or 4))
    with records.open("rb") as src, lzma.open(records.with_suffix(".jsonl.xz"), "wb") as dst:
        shutil.copyfileobj(src, dst)
    records.unlink()
    data = load(rows_paths).to(select_device())
    if args.reward == "match" and learner.win is None:
        learner.win = win_table(round_results(data)).to(data.us.device)
    entry: dict[str, object] = {
        "chunk": chunk,
        "matches": played,
        "call_decisions": int(data.calls_of(CALL).numel()),
        "grand_decisions": int(data.calls_of(GRAND).numel()),
        "play_s": round(t1 - t0),
    }
    stats = asdict(update(learner, data, cfg))
    entry.update({k: v for k, v in stats.items() if k.startswith(("call", "grand", "critic", "adv", "value"))})
    entry["train_s"] = round(time.time() - t1)
    for path in rows_paths:
        path.unlink()
    _export(learner, args, out)
    return entry


def _evaluate(args: argparse.Namespace, out: Path, chunk: int) -> dict[str, dict[str, float]]:
    """Keep the chunk's call actors and duel them, greedy, against every ``--eval`` opponent."""
    snapshots = actor_paths(args, out / "nets", f"_c{chunk:05d}")
    snapshots["tichu-actor" if args.tichu else "grand-actor"].parent.mkdir(exist_ok=True)
    for key, kept in snapshots.items():
        shutil.copy2(actor_paths(args, out)[key], kept)
    learner_ai = with_actors(args.ai, snapshots)
    results: dict[str, dict[str, float]] = {}
    eval_specs = [str(spec) for spec in args.eval] if args.eval else [spec for _, spec in opponents(args)]
    for spec in eval_specs:
        r = duel(
            [f"--ai={learner_ai}", f"--target-score={args.target_score}"],
            [f"--opponent-ai={args.ai if spec == SELF else spec}"],
            deals=args.eval_deals,
            seed=EVAL_SEED + chunk * 1_000_003,
            shards=args.shards,
        )
        results[spec] = {k: r[k] for k in ("win_rate", "win_rate_se", "margin", "margin_se")}
        print(f"   eval vs {spec}: {json.dumps(results[spec])}", flush=True)
    return results


def main() -> None:
    """Run the call loop."""
    args = _parse_args()
    if not PPO_ROWS.exists():
        msg = f"{PPO_ROWS} missing: dart compile exe lib/headless/ppo_rows_from_records.dart -o {PPO_ROWS}"
        raise SystemExit(msg)
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    learner, start = _setup(args, out)
    for chunk in range(start, start + args.chunks):
        print(f"\n=== chunk {chunk} ===", flush=True)
        entry = _chunk(args, learner, out, chunk)
        _save(learner, out, chunk, args)
        if args.eval_every and (chunk + 1) % args.eval_every == 0:
            entry["eval"] = _evaluate(args, out, chunk)
        print("   " + json.dumps(entry), flush=True)
        with (out / "log.jsonl").open("a", encoding="utf-8") as f:
            f.write(json.dumps(entry) + "\n")
    print(f"\ncall actors: {actor_paths(args, out)}")


if __name__ == "__main__":
    main()
