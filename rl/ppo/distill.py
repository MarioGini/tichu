#!/usr/bin/env python3
r"""Teach a fresh play net what another one knows, from self-play records, before PPO goes on with it.

PPO starts from a play net; a larger one cannot start from scratch without losing what the smaller learned. The
student learns softmax(teacher points / T) over the legal actions of every play decision (KL divergence, the
temperature PPO plays with), then ``ppo_loop --init-actor`` continues from it. A deep student (``--deep``,
:mod:`rl.ppo.deep_net`) learns its own two tasks from the same rows (``--tasks``).

``--played=W`` also teaches the move that was played, with cross-entropy: for records of a stronger player than
the teacher (the bot with its search).

  rl/.venv/bin/python -m rl.ppo.distill --teacher=assets/bots/tichu_q_ppo4.safetensors --deep=512,512,8 \
      --records='rl/outputs/ppo/records/*.xz' --out=rl/outputs/deep/student.safetensors
"""

from __future__ import annotations

import argparse
import json
import lzma
import math
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

import torch

from rl.common.qnet import QNetwork, load_qnetwork_from_safetensors, select_device
from rl.play.rollout_train import export_play_net
from rl.ppo.deep_net import DeepPlayNet, DeepShape, is_deep_net, load_deep_net, save_deep_net
from rl.ppo.ppo_data import PpoRows, load
from rl.ppo.ppo_loop import replay_records
from rl.ppo.ppo_train import action_logits, log_softmax
from rl.schema import TOTAL_FEATURE_COUNT

if TYPE_CHECKING:
    from rl.ppo.ppo_train import PlayNet

CHECK_CHUNK = 4096  # decisions per batch of the check on held-out games


@dataclass(frozen=True)
class Weights:
    """What the student learns from: the teacher, the moves played, its own tasks."""

    teacher: float = 1.0
    played: float = 0.0
    tasks: float = 0.0


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a = p.add_argument
    a("--teacher", required=True)
    a("--records", required=True, help="game records (*.games.jsonl.xz; the name may be a pattern)")
    a("--check-records", required=True, help="one file of other games, to measure on")
    a("--files-at-once", type=int, default=1, help="record files per step of the training")
    a("--hidden", default="1024,512,256", help="a plain student's layers")
    a("--deep", default=None, help="a deep student: dim,hidden,blocks")
    a("--init", default=None, help="student to continue from")
    a("--base", default=None, help="a plain net inside the deep student, which then starts by playing exactly as it")
    a("--temperature", type=float, default=5.0)
    a("--teacher-weight", type=float, default=1.0)
    a("--played", type=float, default=0.0, help="weight of the moves played")
    a("--tasks", type=float, default=0.1, help="weight of a deep student's own tasks")
    a("--epochs", type=int, default=1, help="passes over all records")
    a("--batch", type=int, default=1024, help="decisions per minibatch")
    a("--lr", type=float, default=1e-3, help="falls to a fiftieth over the run (a cosine)")
    a("--out", required=True)
    a("--seed", type=int, default=0)
    a("--shards", type=int, default=4)
    return p.parse_args()


def _load_net(path: Path) -> PlayNet:
    device = select_device()
    return load_deep_net(path).to(device) if is_deep_net(path) else load_qnetwork_from_safetensors(path, device)


def _replay(records: list[Path], work: Path, name: str, shards: int) -> list[Path]:
    """Replay ``records`` into rows files."""
    work.mkdir(parents=True, exist_ok=True)
    plain = work / f"{name}.jsonl"
    with plain.open("wb") as dst:
        for number, path in enumerate(records):
            with lzma.open(path) as src:
                for line in src:
                    if line.strip():
                        row = json.loads(line)
                        row["episode"] = row["episode"] * len(records) + number  # matches stay apart
                        dst.write(json.dumps(row, separators=(",", ":")).encode() + b"\n")
    files = replay_records(plain, work / f"{name}.bin", shards, ai=None)
    plain.unlink()
    return files


def _take(files: list[Path]) -> PpoRows:
    """Load rows files and remove them."""
    rows = load(files)
    for path in files:
        path.unlink()
    return rows.to(select_device())


def losses(
    student: PlayNet, teacher: PlayNet, rows: PpoRows, idx: torch.Tensor, temperature: float
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return the mean KL(teacher || student), the mean loss of the moves played, and the sum of the tasks' losses."""
    k = int(idx.numel())
    with torch.no_grad():
        zt, group, offset = action_logits(teacher, rows, idx, temperature)
        lt = log_softmax(zt, group, k)
    trunk = student.trunk(rows, idx) if isinstance(student, DeepPlayNet) else None
    ls = log_softmax(action_logits(student, rows, idx, temperature, trunk)[0], group, k)
    kl = torch.zeros(k, device=ls.device).scatter_add(0, group, lt.exp() * (lt - ls)).mean()
    tasks = torch.zeros((), device=ls.device)
    if isinstance(student, DeepPlayNet) and trunk is not None:
        holders, outcome = student.task_losses(trunk, rows, idx)
        tasks = holders + outcome
    return kl, -ls[offset + rows.chosen[idx]].mean(), tasks


def agreement(student: PlayNet, teacher: PlayNet, rows: PpoRows, temperature: float) -> dict[str, float]:
    """Return the three losses over all plays, and how often the student's best move is the teacher's or the played."""
    plays = rows.plays
    total = dict.fromkeys(("kl", "played", "tasks", "same_best", "same_played", "teacher_same_played"), 0.0)
    with torch.no_grad():
        for i in range(0, plays.numel(), CHECK_CHUNK):
            idx = plays[i : i + CHECK_CHUNK]
            k = int(idx.numel())
            for name, loss in zip(total, losses(student, teacher, rows, idx, temperature), strict=False):
                total[name] += float(loss) * k
            best = [_best(net, rows, idx, temperature) for net in (student, teacher)]
            total["same_best"] += int((best[0] == best[1]).sum())
            total["same_played"] += int((best[0] == rows.chosen[idx]).sum())
            total["teacher_same_played"] += int((best[1] == rows.chosen[idx]).sum())
    return {name: value / plays.numel() for name, value in total.items()}


def _best(net: PlayNet, rows: PpoRows, idx: torch.Tensor, temperature: float) -> torch.Tensor:
    """Return the index of each decision's best action (the first of equals)."""
    z, group, offset = action_logits(net, rows, idx, temperature)
    k, n = int(idx.numel()), z.numel()
    top = torch.full((k,), float("-inf"), device=z.device).scatter_reduce(0, group, z, reduce="amax")
    at = torch.where(z == top[group], torch.arange(n, device=z.device), n)
    return torch.full((k,), n, device=z.device).scatter_reduce(0, group, at, reduce="amin") - offset


def _learn(
    nets: tuple[PlayNet, PlayNet], opt: torch.optim.Optimizer, rows: PpoRows, weights: Weights, run: _Run
) -> float:
    """Run one pass over the play decisions of ``rows`` (``nets``: student, teacher); return the mean loss."""
    student, teacher = nets
    plays = rows.plays
    order = plays[torch.randperm(plays.numel(), device=plays.device)]
    student.train()
    seen = []
    for i in range(0, order.numel(), run.batch):
        for group in opt.param_groups:
            group["lr"] = run.lr(i / order.numel())
        kl, played, tasks = losses(student, teacher, rows, order[i : i + run.batch], run.temperature)
        loss = weights.teacher * kl + weights.played * played + weights.tasks * tasks
        opt.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(student.parameters(), 1.0)
        opt.step()
        seen.append(float(loss.detach()))
    student.eval()
    return sum(seen) / len(seen)


@dataclass
class _Run:
    """Where the run is, for the learning rate."""

    temperature: float
    batch: int
    top_lr: float
    steps: int
    step: int = 0

    def lr(self, part: float) -> float:
        """Return the learning rate ``part`` of the way through the current step: a short warm-up, then a cosine."""
        done = (self.step + part) / self.steps
        warm = min(1.0, (self.step + part + 1e-3) * 10)
        return self.top_lr * warm * (0.02 + 0.98 * 0.5 * (1 + math.cos(math.pi * done)))


def _groups(args: argparse.Namespace) -> list[list[Path]]:
    """Return the record files of every step."""
    records, n = Path(args.records), int(args.files_at_once)
    files = [f for f in sorted(records.parent.glob(records.name)) if f != Path(args.check_records)]
    return [files[i : i + n] for i in range(0, len(files), n)] * int(args.epochs)


def _student(args: argparse.Namespace) -> PlayNet:
    """Return the net that learns: ``--init``, or a fresh one."""
    if not args.init and not args.deep:
        return QNetwork(TOTAL_FEATURE_COUNT, [int(h) for h in args.hidden.split(",")]).to(select_device())
    student: PlayNet
    if args.init:
        student = _load_net(Path(args.init))
    else:
        dim, hidden, blocks = (int(x) for x in args.deep.split(","))
        student = DeepPlayNet(DeepShape(dim, hidden, blocks)).to(select_device())
    if args.base and isinstance(student, DeepPlayNet):
        student.start_from(load_qnetwork_from_safetensors(Path(args.base), select_device()))
    return student


def main() -> None:
    """Distil the teacher into the student."""
    args = _parse_args()
    torch.manual_seed(args.seed)
    out, groups = Path(args.out), _groups(args)
    teacher = _load_net(Path(args.teacher)).eval()
    student = _student(args)
    opt = torch.optim.Adam(student.parameters(), lr=args.lr)
    weights = Weights(args.teacher_weight, args.played, args.tasks)
    run = _Run(args.temperature, args.batch, args.lr, len(groups))
    work = out.parent / "rows"
    check = _take(_replay([Path(args.check_records)], work, "check", args.shards))
    with ThreadPoolExecutor(max_workers=1) as pool:
        following = pool.submit(_replay, groups[0], work, "s0", args.shards)
        for step in range(len(groups)):
            t0 = time.time()
            rows = _take(following.result())
            if step + 1 < len(groups):
                following = pool.submit(_replay, groups[step + 1], work, f"s{step + 1}", args.shards)
            run.step = step
            loss = _learn((student, teacher), opt, rows, weights, run)
            del rows
            entry = {"step": step, "of": len(groups), "loss": loss} | agreement(
                student, teacher, check, args.temperature
            )
            print(json.dumps(entry | {"s": round(time.time() - t0)}), flush=True)
            if isinstance(student, DeepPlayNet):
                save_deep_net(student, out)
            else:
                export_play_net(student, out, 0)
    print(f"student: {out}")


if __name__ == "__main__":
    main()
