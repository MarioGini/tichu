#!/usr/bin/env python3
r"""Distil a play net into a wider one: the student learns the teacher's move distribution on self-play states.

PPO starts from a play net; a wider net cannot start from scratch without losing what the teacher learned. The
student here learns softmax(teacher points / T) over the legal actions of every play decision of the given game
records (KL divergence, the temperature PPO plays with), then ``ppo_loop --init-actor`` continues from it.

  rl/.venv/bin/python -m rl.ppo.distill --teacher=assets/bots/tichu_q_ppo3.safetensors \
      --records=rl/outputs/ppo_run3/records --hidden=1024,512,256 --out=rl/outputs/wide/student.safetensors
"""

from __future__ import annotations

import argparse
import json
import lzma
import subprocess
import time
from pathlib import Path

import torch

from rl.common.qnet import QNetwork, load_qnetwork_from_safetensors, select_device
from rl.play.rollout_train import export_play_net
from rl.ppo.ppo_data import PpoRows, load
from rl.ppo.ppo_loop import PPO_ROWS
from rl.ppo.ppo_train import action_logits, log_softmax
from rl.schema import TOTAL_FEATURE_COUNT

MIN_FILES = 2  # one to learn from, one to validate on


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a = p.add_argument
    a("--teacher", required=True)
    a("--records", required=True, help="folder of game records (*.games.jsonl.xz); the last file validates")
    a("--hidden", default="1024,512,256")
    a("--init", default=None, help="student to continue from")
    a("--temperature", type=float, default=5.0)
    a("--epochs", type=int, default=3)
    a("--batch", type=int, default=1024, help="decisions per minibatch")
    a("--lr", type=float, default=1e-3)
    a("--rows-dir", default=None, help="where the rows files go (default: next to --out)")
    a("--out", required=True)
    a("--seed", type=int, default=0)
    return p.parse_args()


def _rows_file(records: Path, rows_dir: Path) -> Path:
    """Replay ``records`` into a rows file (once) and return it."""
    out = rows_dir / (records.name.split(".")[0] + ".bin")
    if not out.exists():
        tmp = out.with_suffix(".tmp")
        with lzma.open(records) as src, tmp.open("wb") as dst:
            res = subprocess.run([str(PPO_ROWS)], input=src.read(), stdout=dst, stderr=subprocess.PIPE, check=False)
        if res.returncode != 0:
            msg = f"ppo_rows failed on {records}: {res.stderr.decode()}"
            raise RuntimeError(msg)
        tmp.replace(out)
    return out


def _rows_files(records: list[Path], rows_dir: Path) -> list[Path]:
    """Return the rows files of ``records`` (replayed once into ``rows_dir``)."""
    rows_dir.mkdir(parents=True, exist_ok=True)
    return [_rows_file(f, rows_dir) for f in records]


def kl_loss(student: QNetwork, teacher: QNetwork, rows: PpoRows, idx: torch.Tensor, temperature: float) -> torch.Tensor:
    """Return the mean KL(teacher || student) of the decisions ``idx``."""
    k = int(idx.numel())
    with torch.no_grad():
        zt, group, _ = action_logits(teacher, rows, idx, temperature)
        lt = log_softmax(zt, group, k)
    zs, _, _ = action_logits(student, rows, idx, temperature)
    ls = log_softmax(zs, group, k)
    return torch.zeros(k, device=zs.device).scatter_add(0, group, lt.exp() * (lt - ls)).mean()


def agreement(student: QNetwork, teacher: QNetwork, rows: PpoRows, temperature: float) -> tuple[float, float]:
    """Return the mean KL and the share of decisions where both nets' best action is the same."""
    plays = rows.plays
    kls: list[float] = []
    same = 0
    with torch.no_grad():
        for i in range(0, plays.numel(), 8192):
            idx = plays[i : i + 8192]
            k = int(idx.numel())
            kls.append(float(kl_loss(student, teacher, rows, idx, temperature)) * k)
            best = []
            for net in (teacher, student):
                z, group, _ = action_logits(net, rows, idx, temperature)
                top = torch.full((k,), float("-inf"), device=z.device).scatter_reduce(0, group, z, reduce="amax")
                first = torch.full((k,), z.numel(), device=z.device).scatter_reduce(
                    0,
                    group,
                    torch.where(z == top[group], torch.arange(z.numel(), device=z.device), z.numel()),
                    reduce="amin",
                )
                best.append(first)
            same += int((best[0] == best[1]).sum())
    return sum(kls) / plays.numel(), same / plays.numel()


def _train_file(
    student: QNetwork, teacher: QNetwork, opt: torch.optim.Optimizer, path: Path, args: argparse.Namespace
) -> float:
    """Run one pass over the play decisions of the rows file ``path``; return the mean loss."""
    rows = load([path]).to(select_device())
    plays = rows.plays
    order = plays[torch.randperm(plays.numel(), device=plays.device)]
    student.train()
    losses = []
    for i in range(0, order.numel(), args.batch):
        loss = kl_loss(student, teacher, rows, order[i : i + args.batch], args.temperature)
        opt.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(student.parameters(), 1.0)
        opt.step()
        losses.append(float(loss.detach()))
    student.eval()
    return sum(losses) / len(losses)


def main() -> None:
    """Distil the teacher into the student."""
    args = _parse_args()
    torch.manual_seed(args.seed)
    files = sorted(Path(args.records).glob("*.games.jsonl.xz"))
    if len(files) < MIN_FILES:
        msg = f"need at least two record files (the last validates), got {files}"
        raise SystemExit(msg)
    out = Path(args.out)
    teacher = load_qnetwork_from_safetensors(Path(args.teacher), select_device()).eval()
    student = (
        load_qnetwork_from_safetensors(Path(args.init), select_device())
        if args.init
        else QNetwork(TOTAL_FEATURE_COUNT, [int(h) for h in args.hidden.split(",")]).to(select_device())
    )
    opt = torch.optim.Adam(student.parameters(), lr=args.lr)
    rows_files = _rows_files(files, Path(args.rows_dir) if args.rows_dir else out.parent / "rows")
    val = load([rows_files[-1]]).to(select_device())
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, args.epochs * (len(rows_files) - 1))
    for epoch in range(args.epochs):
        for path in rows_files[:-1]:
            t0 = time.time()
            train_kl = _train_file(student, teacher, opt, path, args)
            sched.step()
            kl, same = agreement(student, teacher, val, args.temperature)
            entry = {"epoch": epoch, "file": path.name, "train_kl": train_kl, "val_kl": kl, "val_same_best": same}
            print(json.dumps(entry | {"s": round(time.time() - t0)}), flush=True)
            export_play_net(student, out, 0)
    print(f"student: {out}")


if __name__ == "__main__":
    main()
