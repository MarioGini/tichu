#!/usr/bin/env python3
r"""PPO self-play: the play net samples its moves, a critic that sees every hand judges them, both learn.

Each chunk:

1. **Self-play.** ``headless --format=records --policy-temperature=T`` with the current actor on all four seats
   (calls, schupf, wish and Dragon stay as in v11: ``--gen-args``).
   With ``--call-actor`` the Tichu calls come from a call actor too (:mod:`rl.ppo.call_actor`, drawn:
   ``--sample-calls``), which learns with the play net (or alone: ``--epochs=0``); with ``--grand-actor`` the Grand
   Tichu calls from another.
2. **Rows.** ``build/bin/ppo_rows`` replays the records into one row per play decision and per call decision.
3. **Update.** The first ``--critic-warmup`` chunks fit only the critic, so the advantages mean something before
   the actor moves; then every chunk is one PPO update of the actor and one pass of the critic
   (:mod:`rl.ppo.ppo_train`). Every chunk is used once; there is no gate.

With ``--opponent-ai=SPEC`` (e.g. ``tichubot``) ``--opponent-share`` of every chunk's matches are against that AI,
half from each seating; only the actor's seats there give rows (``ppo_rows --ai=policy``), and the evaluations
duel it too (``vs_opponent``). With ``--pool-share`` that share of the matches is against a frozen earlier actor
(greedy, the heuristic's calls): the starting actor or a snapshot kept every ``--snapshot-every`` chunks, drawn
anew for each seating of each chunk, so the actor cannot win by beating only its latest self.

``--call-boost=B`` (and ``--grand-boost``) make the actor's seats call more than the heuristic during training:
fixed call actors that call as the heuristic plus ``B`` on the logit, drawn. The play net then meets many more
rounds with a call on the table, as caller, partner and defender. The evaluations call by the heuristic.

Every ``--eval-every`` chunks the greedy actor duels the starting actor (``--eval-deals`` duplicate deals). The
state after each chunk is in ``--out-dir/state.pt``, so a stopped loop goes on where it stopped; the records
of each chunk are kept (``records/``, xz) as the data of later trainers.

  dart compile exe lib/headless/headless.dart -o build/bin/headless
  dart compile exe lib/headless/ppo_rows_from_records.dart -o build/bin/ppo_rows
  rl/.venv/bin/python -m rl.ppo.ppo_loop --out-dir=rl/outputs/ppo1 --chunks=100 --chunk-matches=1000
"""

from __future__ import annotations

import argparse
import json
import lzma
import os
import random
import shlex
import shutil
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict
from pathlib import Path
from typing import NamedTuple

import torch

from rl.common.headless_runner import REPO_ROOT, run_headless_sharded
from rl.common.qnet import carries_belief, load_qnetwork_from_safetensors, select_device
from rl.eval.duel import duel
from rl.play.rollout_train import export_play_net
from rl.ppo.call_actor import CallActor, load_call_actor, save_call_actor
from rl.ppo.critic import load_critic, save_critic
from rl.ppo.holders import holder_head
from rl.ppo.match_value import round_results, win_table
from rl.ppo.ppo_data import CALL, GRAND, load
from rl.ppo.ppo_train import Learner, PpoConfig, chosen_probability, critic_pass, update

PPO_ROWS = Path(os.environ.get("TICHU_PPO_ROWS") or REPO_ROOT / "build" / "bin" / "ppo_rows")
EVAL_SEED = 31_337  # plus the chunk: fresh deals every time
POLICY_AI = "policy"  # the actor's seats in the records of games against --opponent-ai
POOL_AI = "pool"  # the frozen actor's seats in the records of pool matches
OPPONENT_EPISODES = 10_000_000  # episode offset of each seating against --opponent-ai, then of the pool's


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a = p.add_argument
    a("--out-dir", required=True)
    a("--init-actor", default="assets/bots/tichu_q_v10.safetensors", help="play net to start from")
    a("--critic", default="assets/bots/tichu_value_v1.safetensors", help="value transformer to start from")
    a("--chunks", type=int, default=10, help="chunks to run in this call")
    a("--chunk-matches", type=int, default=1000, help="self-play matches per chunk (~10 rounds each)")
    a("--target-score", type=int, default=1000)
    a("--gen-args", default="--schupf-rule", help="extra headless arguments of the self-play (v11's schupf)")
    a("--eval-opponent-args", default="--opponent-schupf-rule", help="the starting actor's other components in duels")
    a("--temperature", type=float, default=10.0, help="points per logit of the sampled policy")
    a("--reward", choices=("points", "match"), default="points", help="the round's points, or the match won")
    a("--lam", type=float, default=0.95)
    a("--clip", type=float, default=0.2)
    a("--entropy", type=float, default=0.01)
    a("--epochs", type=int, default=2)
    a("--batch", type=int, default=512, help="decisions per actor minibatch")
    a("--actor-lr", type=float, default=1e-5)
    a("--critic-lr", type=float, default=3e-5)
    a("--target-kl", type=float, default=0.03)
    a("--critic-warmup", type=int, default=2, help="chunks that train only the critic")
    a("--critic-fraction", type=float, default=1.0, help="share of each chunk the critic trains on")
    a("--call-actor", action="store_true", help="learn the Tichu calls too (a call actor)")
    a("--init-call-actor", default=None, help="call actor to start from (default: one that calls as the heuristic)")
    a("--grand-actor", action="store_true", help="learn the Grand Tichu calls too (a call actor of its own)")
    a("--init-grand-actor", default=None, help="Grand Tichu actor to start from (default: the heuristic's calls)")
    a("--call-lr", type=float, default=1e-4)
    a("--call-epochs", type=int, default=4)
    a("--holders", type=float, default=0.0, help="weight of the extra task: who holds each unseen card")
    a("--holder-lr", type=float, default=1e-3)
    a("--opponent-ai", default=None, help="an AI (headless --opponent-ai, e.g. tichubot) the actor also plays")
    a("--opponent-share", type=float, default=0.5, help="share of each chunk's matches against --opponent-ai")
    a("--pool-share", type=float, default=0.0, help="share of each chunk's matches against a frozen earlier actor")
    a("--snapshot-every", type=int, default=5, help="chunks between the actors the pool keeps")
    a("--call-boost", type=float, default=None, help="training only: the heuristic's Tichu calls plus B on the logit")
    a("--grand-boost", type=float, default=None, help="training only: the heuristic's Grand calls plus B on the logit")
    a("--eval-every", type=int, default=5, help="duel the starting actor every N chunks (0 = never)")
    a("--eval-deals", type=int, default=400)
    a("--shards", type=int, default=8)
    a("--seed", type=int, default=1)
    args = p.parse_args()
    if args.call_boost is not None and args.call_actor:
        p.error("--call-boost fixes the Tichu calls; --call-actor learns them")
    if args.grand_boost is not None and args.grand_actor:
        p.error("--grand-boost fixes the Grand Tichu calls; --grand-actor learns them")
    if (args.opponent_share if args.opponent_ai else 0.0) + args.pool_share >= 1:
        p.error("--opponent-share and --pool-share leave no self-play")
    return args


def _call_paths(folder: Path, suffix: str = "") -> tuple[Path, Path]:
    """Return where the Tichu and the Grand Tichu call actors are in ``folder`` (``suffix``: a chunk's)."""
    return folder / f"call_actor{suffix}.safetensors", folder / f"grand_actor{suffix}.safetensors"


def _boost_paths(folder: Path) -> tuple[Path, Path]:
    """Return where the boosted Tichu and Grand Tichu call actors of ``--call-boost``, ``--grand-boost`` are."""
    return folder / "boost_tichu.safetensors", folder / "boost_grand.safetensors"


def boosted_actor(boost: float) -> CallActor:
    """Return a call actor that calls as the heuristic with ``boost`` added to its logit."""
    actor = CallActor.fresh()
    last = [m for m in actor.residual.net if isinstance(m, torch.nn.Linear)][-1]
    with torch.no_grad():
        last.bias.fill_(boost)
    return actor


def _call_args(
    args: argparse.Namespace, paths: tuple[Path, Path], *, sample: bool, boosts: tuple[Path, Path] | None = None
) -> list[str]:
    """Return the headless arguments of the call actors at ``paths`` (those ``--call-actor``, ``--grand-actor`` ask).

    With ``boosts`` (training) the boosted actors of ``--call-boost``, ``--grand-boost`` call in their place.
    """
    tichu = paths[0] if args.call_actor else boosts[0] if boosts and args.call_boost is not None else None
    grand = paths[1] if args.grand_actor else boosts[1] if boosts and args.grand_boost is not None else None
    out = [
        *([f"--tichu-actor={tichu}"] if tichu else []),
        *([f"--grand-actor={grand}"] if grand else []),
    ]
    return [*out, "--sample-calls"] if out and sample else out


class _Part(NamedTuple):
    """The matches of a chunk against one kind of opponent: ``--opponent-ai`` (0) or the pool (1)."""

    number: int
    share: float
    opponents: tuple[list[str], list[str]]  # the opponent's headless arguments of either seating


def _side_matches(args: argparse.Namespace, base: list[str], seed: int, records: Path, part: _Part) -> None:
    """Append ``--chunk-matches`` times the part's share of matches to ``records``, half from each seating.

    Their episodes move past the self-play's (``OPPONENT_EPISODES`` per part and seating), so every match keeps its
    own number. The pool's records (``--opponent-policy``) get the ``ais`` the replay picks the actor's seats by.
    """
    per_side = round(args.chunk_matches * part.share / 2)
    for side, (opponent, seating) in enumerate(zip(part.opponents, ([], ["--swap-teams"]), strict=True)):
        tmp = records.with_suffix(f".vs{part.number}{side}")
        run_headless_sharded(
            base_args=[*base, *opponent, *seating],
            seed=seed + 10 * part.number + side + 1,
            episodes=per_side,
            output_path=tmp,
            shards=args.shards,
        )
        pool = [POLICY_AI, POOL_AI] * 2 if side == 0 else [POOL_AI, POLICY_AI] * 2
        with tmp.open(encoding="utf-8") as src, records.open("a", encoding="utf-8") as dst:
            for line in src:
                if line.strip():
                    row = json.loads(line)
                    row["episode"] += OPPONENT_EPISODES * (2 * part.number + side + 1)
                    if part.number == 1 and row.get("game_record"):
                        row["ais"] = pool
                    dst.write(json.dumps(row, separators=(",", ":")) + "\n")
        tmp.unlink()


def pool_members(args: argparse.Namespace, out: Path) -> list[Path]:
    """Return the frozen actors the pool draws from: the starting actor and the kept snapshots."""
    return [Path(args.init_actor), *sorted((out / "pool").glob("actor_c*.safetensors"))]


def _self_play(args: argparse.Namespace, actor_path: Path, chunk: int, out: Path) -> list[Path]:
    """Play the chunk's matches and replay them into PPO rows; return the rows files.

    With ``--opponent-ai`` a share of the matches is against that AI, and only the actor's seats there give rows.
    """
    records = out / "records" / f"c{chunk:05d}.games.jsonl"
    rows = out / "rows" / f"c{chunk:05d}.bin"
    rows.parent.mkdir(parents=True, exist_ok=True)
    base = [
        "--format=records",
        f"--nn-policy={actor_path}",
        f"--policy-temperature={args.temperature}",
        f"--target-score={args.target_score}",
        *_call_args(args, _call_paths(out), sample=True, boosts=_boost_paths(out)),
        *shlex.split(args.gen_args),
    ]
    seed = args.seed * 1_000_003 + chunk * 7919
    share = (args.opponent_share if args.opponent_ai else 0.0) + args.pool_share
    run_headless_sharded(
        base_args=base,
        seed=seed,
        episodes=round(args.chunk_matches * (1 - share)),
        output_path=records,
        shards=args.shards,
    )
    if args.opponent_ai:
        ai = [f"--opponent-ai={args.opponent_ai}"]
        _side_matches(args, base, seed, records, _Part(0, args.opponent_share, (ai, ai)))
    if args.pool_share:
        members = pool_members(args, out)
        draw = random.Random(seed)
        rest = shlex.split(args.eval_opponent_args)
        frozen = (
            [f"--opponent-policy={draw.choice(members)}", *rest],
            [f"--opponent-policy={draw.choice(members)}", *rest],
        )
        _side_matches(args, base, seed, records, _Part(1, args.pool_share, frozen))
    with ThreadPoolExecutor(max_workers=1) as pool:
        kept = pool.submit(_compress, records)
        files = _replay(records, rows, args.shards)
        kept.result()
    records.unlink()
    return files


def _compress(records: Path) -> None:
    """Keep ``records`` as xz."""
    with records.open("rb") as src, lzma.open(records.with_suffix(".jsonl.xz"), "wb") as dst:
        shutil.copyfileobj(src, dst)


def _replay(records: Path, rows: Path, shards: int) -> list[Path]:
    """Replay ``records`` into ``shards`` rows files next to ``rows`` in parallel, whole matches in each."""
    parts: list[list[bytes]] = [[] for _ in range(shards)]
    with records.open("rb") as src:
        for line in src:
            if line.strip():
                parts[json.loads(line)["episode"] % shards].append(line)

    def replay(shard: int) -> Path:
        out = rows.with_suffix(f".{shard:02d}.bin")
        with out.open("wb") as dst:
            res = subprocess.run(
                [str(PPO_ROWS), f"--ai={POLICY_AI}"],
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
    actor = load_qnetwork_from_safetensors(Path(args.init_actor), device)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=args.actor_lr),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=args.critic_lr),
        scale=scale,
    )
    if args.call_actor:
        call = load_call_actor(Path(args.init_call_actor)) if args.init_call_actor else CallActor.fresh()
        learner.call_actor = call.to(device)
        learner.call_opt = torch.optim.Adam(call.parameters(), lr=args.call_lr)
    if args.grand_actor:
        grand = load_call_actor(Path(args.init_grand_actor)) if args.init_grand_actor else CallActor.fresh()
        learner.grand_actor = grand.to(device)
        learner.grand_opt = torch.optim.Adam(grand.parameters(), lr=args.call_lr)
    if args.holders:
        head = holder_head(actor).to(device)
        learner.holder_head = head
        learner.holder_opt = torch.optim.Adam(head.parameters(), lr=args.holder_lr)
    start = 0
    state_path = out / "state.pt"
    if state_path.exists():
        state = torch.load(state_path, map_location=device, weights_only=False)
        for name in _state_names(learner):
            # A part this run adds (a new call actor) starts fresh.
            if name in state:
                getattr(learner, name).load_state_dict(state[name])
        # The learning rates of this call, not the saved ones.
        lrs = [(learner.actor_opt, args.actor_lr), (learner.critic_opt, args.critic_lr)]
        lrs += [(opt, args.call_lr) for opt in (learner.call_opt, learner.grand_opt) if opt is not None]
        for opt, lr in lrs:
            for group in opt.param_groups:
                group["lr"] = lr
        start = int(state["chunk"]) + 1
        print(f"resuming after chunk {start - 1}", flush=True)
    learner.actor.eval()
    learner.critic.eval()
    return learner, start


def _state_names(learner: Learner) -> tuple[str, ...]:
    """Return the learner's parts a resume restores."""
    calls = ("call_actor", "call_opt") if learner.call_actor is not None else ()
    grand = ("grand_actor", "grand_opt") if learner.grand_actor is not None else ()
    holders = ("holder_head", "holder_opt") if learner.holder_head is not None else ()
    return ("actor", "critic", "actor_opt", "critic_opt", *calls, *grand, *holders)


def _save(learner: Learner, out: Path, chunk: int, args: argparse.Namespace) -> None:
    """Write the state a stopped loop resumes from, and the critic for Dart."""
    state = {name: getattr(learner, name).state_dict() for name in _state_names(learner)}
    tmp = out / "state.tmp"
    torch.save({**state, "chunk": chunk, "args": vars(args)}, tmp)
    tmp.replace(out / "state.pt")
    save_critic(learner.critic, learner.scale, out / "critic.safetensors")


def _evaluate(args: argparse.Namespace, out: Path, chunk: int, *, calls: bool = True) -> dict[str, float]:
    """Keep the chunk's actors and duel them, greedy, against the starting actor with the heuristic's calls.

    Without ``calls`` both sides call by the heuristic: the play net's own strength.
    """
    snapshot = out / "nets" / f"actor_c{chunk:05d}.safetensors"
    snapshot.parent.mkdir(exist_ok=True)
    shutil.copy2(out / "actor.safetensors", snapshot)
    snapshots = _call_paths(out / "nets", f"_c{chunk:05d}")
    for kept, current in zip(snapshots, _call_paths(out), strict=True):
        if current.exists():
            shutil.copy2(current, kept)
    call_args = _call_args(args, snapshots, sample=False) if calls else []
    r = duel(
        [f"--nn-policy={snapshot}", *call_args, *shlex.split(args.gen_args)],
        [f"--opponent-policy={args.init_actor}", *shlex.split(args.eval_opponent_args)],
        deals=args.eval_deals,
        seed=EVAL_SEED + chunk * 1_000_003,
        shards=args.shards,
    )
    return {k: r[k] for k in ("win_rate", "win_rate_se", "margin", "margin_se")}


def _evaluate_opponent(args: argparse.Namespace, out: Path, chunk: int) -> dict[str, float]:
    """Duel the chunk's actor (kept by :func:`_evaluate`), greedy, against ``--opponent-ai``."""
    snapshot = out / "nets" / f"actor_c{chunk:05d}.safetensors"
    snapshots = _call_paths(out / "nets", f"_c{chunk:05d}")
    r = duel(
        [f"--nn-policy={snapshot}", *_call_args(args, snapshots, sample=False), *shlex.split(args.gen_args)],
        [f"--opponent-ai={args.opponent_ai}"],
        deals=args.eval_deals,
        seed=EVAL_SEED + chunk * 1_000_003,
        shards=args.shards,
    )
    return {k: r[k] for k in ("win_rate", "win_rate_se", "margin", "margin_se")}


def _chunk(args: argparse.Namespace, learner: Learner, out: Path, chunk: int) -> dict[str, object]:
    """Play, replay and learn one chunk; return its log entry."""
    cfg = PpoConfig(
        temperature=args.temperature,
        lam=args.lam,
        clip=args.clip,
        entropy=args.entropy,
        epochs=args.epochs,
        batch=args.batch,
        target_kl=args.target_kl,
        critic_fraction=args.critic_fraction,
        call_epochs=args.call_epochs,
        holders=args.holders,
    )
    t0 = time.time()
    actor_path = out / "actor.safetensors"
    _export(learner, out)
    rows_paths = _self_play(args, actor_path, chunk, out)
    t1 = time.time()
    rows = load(rows_paths).to(select_device())
    if args.reward == "match" and learner.win is None:
        learner.win = win_table(round_results(rows)).to(rows.us.device)
    entry: dict[str, object] = {
        "chunk": chunk,
        "decisions": rows.decisions,
        "call_decisions": int(rows.calls_of(CALL).numel()),
        "grand_decisions": int(rows.calls_of(GRAND).numel()),
        "play_s": round(t1 - t0),
    }
    if chunk < args.critic_warmup:
        entry["critic_loss"] = critic_pass(learner, rows, cfg.critic_batch, cfg.critic_fraction)
        entry["p_chosen"] = chosen_probability(learner.actor, rows, cfg.temperature)
    else:
        entry.update(asdict(update(learner, rows, cfg)))
    entry["train_s"] = round(time.time() - t1)
    for path in rows_paths:
        path.unlink()
    _export(learner, out)
    return entry


def _export(learner: Learner, out: Path) -> None:
    """Write the actors for Dart."""
    export_play_net(learner.actor, out / "actor.safetensors", 0)
    for actor, path in zip((learner.call_actor, learner.grand_actor), _call_paths(out), strict=True):
        if actor is not None:
            save_call_actor(actor, path)


def main() -> None:
    """Run the PPO loop."""
    args = _parse_args()
    if not PPO_ROWS.exists():
        msg = f"{PPO_ROWS} missing: dart compile exe lib/headless/ppo_rows_from_records.dart -o {PPO_ROWS}"
        raise SystemExit(msg)
    if carries_belief(Path(args.init_actor)):
        msg = f"{args.init_actor} reads belief inputs; the PPO rows do not carry them yet"
        raise SystemExit(msg)
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    learner, start = _setup(args, out)
    for boost, path in zip((args.call_boost, args.grand_boost), _boost_paths(out), strict=True):
        if boost is not None:
            save_call_actor(boosted_actor(boost), path)
    for chunk in range(start, start + args.chunks):
        print(f"\n=== chunk {chunk} ===", flush=True)
        entry = _chunk(args, learner, out, chunk)
        _save(learner, out, chunk, args)
        if args.pool_share and (chunk + 1) % args.snapshot_every == 0:
            (out / "pool").mkdir(exist_ok=True)
            shutil.copy2(out / "actor.safetensors", out / "pool" / f"actor_c{chunk:05d}.safetensors")
        if args.eval_every and (chunk + 1) % args.eval_every == 0:
            entry["vs_init"] = _evaluate(args, out, chunk)
            if learner.call_actor is not None or learner.grand_actor is not None:
                entry["vs_init_play"] = _evaluate(args, out, chunk, calls=False)
            if args.opponent_ai:
                entry["vs_opponent"] = _evaluate_opponent(args, out, chunk)
        print("   " + json.dumps(entry), flush=True)
        with (out / "log.jsonl").open("a", encoding="utf-8") as f:
            f.write(json.dumps(entry) + "\n")
    print(f"\nactor: {out / 'actor.safetensors'}  critic: {out / 'critic.safetensors'}")


if __name__ == "__main__":
    main()
