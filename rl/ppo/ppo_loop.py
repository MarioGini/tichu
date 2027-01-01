#!/usr/bin/env python3
r"""PPO self-play: the play net samples its moves, a critic that sees every hand judges them, both learn.

Each chunk:

1. **Self-play.** ``headless --format=records --policy-temperature=T`` with the current actor on all four seats
   (calls, schupf, wish and Dragon stay fixed: ``--gen-args``).
   With ``--call-actor`` the Tichu calls come from a call actor too (:mod:`rl.ppo.call_actor`, drawn:
   ``--sample-calls``), which learns with the play net (or alone: ``--epochs=0``); with ``--grand-actor`` the Grand
   Tichu calls from another, with ``--schupf-actor`` the passes from the schupf net (:mod:`rl.ppo.schupf_actor`).
2. **Rows.** ``build/bin/ppo_rows`` replays the records into one row per play decision and per call decision.
3. **Update.** The first ``--critic-warmup`` chunks fit only the critic, so the advantages mean something before
   the actor moves; then every chunk is one PPO update of the actor and one pass of the critic
   (:mod:`rl.ppo.ppo_train`). Every chunk is used once; there is no gate.

With ``--opponent-ai=SPEC`` (e.g. ``tichubot``) ``--opponent-share`` of every chunk's matches are against that AI,
half from each seating; only the actor's seats there give rows (``ppo_rows --ai=policy``), and the evaluations
duel it too (``vs_opponent``).

With ``--pool-share`` that share of the matches is against earlier versions of the actor instead: every
``--pool-every`` chunks the actor joins ``--out-dir/pool`` (the starting actor is its first member), and each chunk
draws one member per seating. They play greedily with the shipped bot's schupf and calls, without search.

With ``--magnet=W`` the update is pulled towards an earlier actor, replaced by the current one every
``--magnet-every`` chunks (:mod:`rl.ppo.magnet`); use it with ``--entropy=0``.

Every ``--eval-every`` chunks the greedy actor duels the starting actor (``--eval-deals`` duplicate deals). The
state after each chunk is in ``--out-dir/state.pt``, so a stopped loop goes on where it stopped; the records
of each chunk are kept (``records/``, xz) as the data of later trainers.

  dart compile exe lib/headless/headless.dart -o build/bin/headless
  dart compile exe lib/headless/ppo_rows_from_records.dart -o build/bin/ppo_rows
  rl/.venv/bin/python -m rl.ppo.ppo_loop --out-dir=rl/outputs/ppo1 --chunks=100 --chunk-matches=1000
"""

from __future__ import annotations

import argparse
import copy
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

import torch

from rl.common.headless_runner import REPO_ROOT, run_headless_sharded
from rl.common.qnet import carries_belief, export_safetensors, load_mlp, load_qnetwork_from_safetensors, select_device
from rl.eval.duel import duel
from rl.play.rollout_train import export_play_net
from rl.ppo.call_actor import CallActor, load_call_actor, save_call_actor
from rl.ppo.critic import load_critic, save_critic
from rl.ppo.deep_net import DeepPlayNet, is_deep_net, load_deep_net, save_deep_net
from rl.ppo.holders import holder_head
from rl.ppo.match_value import round_results, win_table
from rl.ppo.ppo_data import CALL, GRAND, SCHUPF, load
from rl.ppo.ppo_train import Learner, PpoConfig, chosen_probability, critic_pass, update

PPO_ROWS = Path(os.environ.get("TICHU_PPO_ROWS") or REPO_ROOT / "build" / "bin" / "ppo_rows")
EVAL_SEED = 31_337  # plus the chunk: fresh deals every time
POLICY_AI = "policy"  # the actor's seats in the records of games against --opponent-ai
OPPONENT_EPISODES = 10_000_000  # episode offset of each seating against --opponent-ai


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a = p.add_argument
    a("--out-dir", required=True)
    a("--init-actor", default="assets/bots/tichu_q_ppo4.safetensors", help="play net to start from (plain or deep)")
    a("--critic", default="assets/bots/tichu_value_v3.safetensors", help="value transformer to start from")
    a("--chunks", type=int, default=10, help="chunks to run in this call")
    a("--chunk-matches", type=int, default=1000, help="self-play matches per chunk (~10 rounds each)")
    a("--target-score", type=int, default=1000)
    a("--gen-args", default="--schupf-rule", help="extra headless arguments of the self-play (its schupf)")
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
    a("--schupf-actor", action="store_true", help="learn the schupf too (then none in --gen-args)")
    a("--init-schupf-actor", default="assets/bots/tichu_schupf_ppo1.safetensors", help="schupf net to start from")
    a("--schupf-lr", type=float, default=1e-4)
    a("--schupf-lam", type=float, default=0.9, help="--lam of the schupf")
    a("--call-lr", type=float, default=1e-4)
    a("--call-epochs", type=int, default=4)
    a(
        "--holders",
        type=float,
        default=0.0,
        help="weight of the extra task: who holds each unseen card (a deep net: and how the round ends)",
    )
    a("--holder-lr", type=float, default=1e-3)
    a("--opponent-ai", default=None, help="an AI (headless --opponent-ai, e.g. tichubot) the actor also plays")
    a("--opponent-share", type=float, default=0.5, help="share of each chunk's matches against --opponent-ai")
    a("--pool-share", type=float, default=0.0, help="share of each chunk's matches against earlier actors")
    a("--pool-every", type=int, default=5, help="chunks between the actors that join the pool")
    a("--magnet", type=float, default=0.0, help="weight of the pull towards an earlier actor (0 = none)")
    a("--magnet-uniform", type=float, default=0.2, help="share of uniform play in the magnet")
    a("--magnet-every", type=int, default=10, help="chunks until the current actor becomes the magnet")
    a("--eval-every", type=int, default=5, help="duel the starting actor every N chunks (0 = never)")
    a("--eval-deals", type=int, default=400)
    a("--shards", type=int, default=8)
    a("--seed", type=int, default=1)
    args = p.parse_args()
    if args.pool_share and args.opponent_ai:
        p.error("--pool-share and --opponent-ai both set the opponents: choose one")
    return args


def _call_paths(folder: Path, suffix: str = "") -> tuple[Path, Path, Path]:
    """Return where the Tichu, Grand Tichu and schupf actors are in ``folder`` (``suffix``: a chunk's)."""
    call, grand, schupf = (folder / f"{name}_actor{suffix}.safetensors" for name in ("call", "grand", "schupf"))
    return call, grand, schupf


def _call_args(args: argparse.Namespace, paths: tuple[Path, Path, Path], *, sample: bool) -> list[str]:
    """Return the headless arguments of the call and schupf actors at ``paths`` (those that ``args`` ask for)."""
    calls = [
        *([f"--tichu-actor={paths[0]}"] if args.call_actor else []),
        *([f"--grand-actor={paths[1]}"] if args.grand_actor else []),
    ]
    schupf = [f"--schupf-net={paths[2]}"] if args.schupf_actor else []
    if not sample:
        return calls + schupf
    return [*calls, *(["--sample-calls"] if calls else []), *schupf, *(["--sample-schupf"] if schupf else [])]


def _pool_ai(net: Path) -> str:
    """Return the AI spec of a pool member: the shipped bot without search, around its play net."""
    return f"v12:search=off,net={net}"


def _join_pool(args: argparse.Namespace, out: Path, chunk: int) -> None:
    """Add the actor of this chunk to the pool when it is due (chunk 0: the starting actor)."""
    if args.pool_share and chunk % args.pool_every == 0:
        pool = out / "pool"
        pool.mkdir(exist_ok=True)
        shutil.copy2(out / "actor.safetensors", pool / f"actor_c{chunk:05d}.safetensors")


def _opponents(args: argparse.Namespace, out: Path, chunk: int) -> tuple[float, tuple[str, str]]:
    """Return the share of this chunk's matches that is not self-play, and the opponent's AI of each seating."""
    if args.opponent_ai:
        ai = str(args.opponent_ai)
        return float(args.opponent_share), (ai, ai)
    if not args.pool_share:
        return 0.0, ("", "")
    members = sorted((out / "pool").glob("*.safetensors"))
    first, second = random.Random(f"{args.seed}:{chunk}").choices(members, k=2)
    return float(args.pool_share), (_pool_ai(first), _pool_ai(second))


def _opponent_matches(
    args: argparse.Namespace, base: list[str], seed: int, records: Path, opponents: tuple[float, tuple[str, str]]
) -> None:
    """Append the matches against ``opponents`` (:func:`_opponents`) to ``records``, half from each seating.

    Their episodes move past the self-play's (``OPPONENT_EPISODES`` per seating), so every match keeps its own number.
    """
    share, ais = opponents
    per_side = round(args.chunk_matches * share / 2)
    for side, seating in enumerate(([], ["--swap-teams"])):
        part = records.with_suffix(f".vs{side}")
        run_headless_sharded(
            base_args=[*base, f"--opponent-ai={ais[side]}", *seating],
            seed=seed + side + 1,
            episodes=per_side,
            output_path=part,
            shards=args.shards,
        )
        with part.open(encoding="utf-8") as src, records.open("a", encoding="utf-8") as dst:
            for line in src:
                if line.strip():
                    row = json.loads(line)
                    row["episode"] += OPPONENT_EPISODES * (side + 1)
                    dst.write(json.dumps(row, separators=(",", ":")) + "\n")
        part.unlink()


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
        *_call_args(args, _call_paths(out), sample=True),
        *shlex.split(args.gen_args),
    ]
    seed = args.seed * 1_000_003 + chunk * 7919
    opponents = _opponents(args, out, chunk)
    share = opponents[0]
    run_headless_sharded(
        base_args=base,
        seed=seed,
        episodes=round(args.chunk_matches * (1 - share)),
        output_path=records,
        shards=args.shards,
    )
    if share:
        _opponent_matches(args, base, seed, records, opponents)
    with ThreadPoolExecutor(max_workers=1) as pool:
        kept = pool.submit(_compress, records)
        files = replay_records(records, rows, args.shards)
        kept.result()
    records.unlink()
    return files


def _compress(records: Path) -> None:
    """Keep ``records`` as xz."""
    with records.open("rb") as src, lzma.open(records.with_suffix(".jsonl.xz"), "wb") as dst:
        shutil.copyfileobj(src, dst)


def replay_records(records: Path, rows: Path, shards: int, ai: str | None = POLICY_AI) -> list[Path]:
    """Replay ``records`` into ``shards`` rows files next to ``rows`` in parallel, whole matches in each.

    Only the seats of ``ai`` give rows where the records name the players (None: every seat).
    """
    parts: list[list[bytes]] = [[] for _ in range(shards)]
    with records.open("rb") as src:
        for line in src:
            if line.strip():
                parts[json.loads(line)["episode"] % shards].append(line)

    def replay(shard: int) -> Path:
        out = rows.with_suffix(f".{shard:02d}.bin")
        with out.open("wb") as dst:
            res = subprocess.run(
                [str(PPO_ROWS), *([f"--ai={ai}"] if ai is not None else [])],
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


def _add_call_and_schupf_actors(args: argparse.Namespace, learner: Learner) -> None:
    """Give ``learner`` the call and schupf actors that ``args`` ask for."""
    device = select_device()
    if args.call_actor:
        call = load_call_actor(Path(args.init_call_actor)) if args.init_call_actor else CallActor.fresh()
        learner.call_actor = call.to(device)
        learner.call_opt = torch.optim.Adam(call.parameters(), lr=args.call_lr)
    if args.grand_actor:
        grand = load_call_actor(Path(args.init_grand_actor)) if args.init_grand_actor else CallActor.fresh()
        learner.grand_actor = grand.to(device)
        learner.grand_opt = torch.optim.Adam(grand.parameters(), lr=args.call_lr)
    if args.schupf_actor:
        schupf = load_mlp(Path(args.init_schupf_actor)).to(device)
        learner.schupf_actor = schupf
        learner.schupf_opt = torch.optim.Adam(schupf.parameters(), lr=args.schupf_lr)


def _setup(args: argparse.Namespace, out: Path) -> tuple[Learner, int]:
    """Return the learner (resumed from ``out/state.pt`` when there) and the first chunk to run."""
    device = select_device()
    critic, scale = load_critic(Path(args.critic))
    critic.to(device)
    init = Path(args.init_actor)
    actor = load_deep_net(init).to(device) if is_deep_net(init) else load_qnetwork_from_safetensors(init, device)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=args.actor_lr),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=args.critic_lr),
        scale=scale,
    )
    _add_call_and_schupf_actors(args, learner)
    if args.holders and not isinstance(actor, DeepPlayNet):  # a deep net brings its own tasks
        head = holder_head(actor).to(device)
        learner.holder_head = head
        learner.holder_opt = torch.optim.Adam(head.parameters(), lr=args.holder_lr)
    if args.magnet:
        learner.magnet = copy.deepcopy(actor)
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
        lrs += [(learner.schupf_opt, args.schupf_lr)] if learner.schupf_opt is not None else []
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
    schupf = ("schupf_actor", "schupf_opt") if learner.schupf_actor is not None else ()
    holders = ("holder_head", "holder_opt") if learner.holder_head is not None else ()
    magnet = ("magnet",) if learner.magnet is not None else ()
    return ("actor", "critic", "actor_opt", "critic_opt", *calls, *grand, *schupf, *holders, *magnet)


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
        schupf_lam=args.schupf_lam,
        holders=args.holders,
        magnet=args.magnet,
        magnet_uniform=args.magnet_uniform,
    )
    t0 = time.time()
    actor_path = out / "actor.safetensors"
    _export(learner, out)
    _join_pool(args, out, chunk)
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
        "schupf_decisions": int(rows.calls_of(SCHUPF).numel()),
        "play_s": round(t1 - t0),
    }
    if chunk < args.critic_warmup:
        entry["critic_loss"] = critic_pass(learner, rows, cfg.critic_batch, cfg.critic_fraction)
        entry["p_chosen"] = chosen_probability(learner.actor, rows, cfg.temperature)
    else:
        entry.update(asdict(update(learner, rows, cfg)))
        if learner.magnet is not None and (chunk + 1) % args.magnet_every == 0:
            learner.magnet.load_state_dict(learner.actor.state_dict())
    entry["train_s"] = round(time.time() - t1)
    for path in rows_paths:
        path.unlink()
    _export(learner, out)
    return entry


def _export(learner: Learner, out: Path) -> None:
    """Write the actors for Dart."""
    if isinstance(learner.actor, DeepPlayNet):
        save_deep_net(learner.actor, out / "actor.safetensors")
    else:
        export_play_net(learner.actor, out / "actor.safetensors", 0)
    *calls, schupf = _call_paths(out)
    for actor, path in zip((learner.call_actor, learner.grand_actor), calls, strict=True):
        if actor is not None:
            save_call_actor(actor, path)
    if learner.schupf_actor is not None:
        export_safetensors(learner.schupf_actor, schupf)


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
    for chunk in range(start, start + args.chunks):
        print(f"\n=== chunk {chunk} ===", flush=True)
        entry = _chunk(args, learner, out, chunk)
        _save(learner, out, chunk, args)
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
