#!/usr/bin/env python3
r"""Tichu and Grand Tichu calls from a first-out net: who goes out first, given the hand and whether it calls.

PPO judges a call by the whole round's result, whose spread (about 100 points) mostly comes from the play after
the call. The call's own worth is its bonus times (2 P(the caller goes out first) - 1), and who goes out first is
known for every seat of every round, called or not. This trainer fits, per kind (Tichu, Grand Tichu), one net on
the learner's seat-rounds of game records (``rl.ppo.call_loop``'s, whose calls are drawn, so borderline hands
are seen both ways):

- inputs: the call features of the seat's first decision of that kind, the heuristic's margin, and whether the
  seat called (for Tichu: at any of its decisions before its first card);
- outputs: who goes out first (me, left, partner, right) and ``rest``, the round's us-minus-them points less the
  bonuses of the calls known at the decision and of the seat's own: card points and the later calls.

The value of an answer is ``rest`` plus each known call's bonus times (2 P(that seat first) - 1), signed by team;
the gain of calling is the value with the call minus without. It is distilled into a call actor
(:class:`rl.ppo.call_actor.CallActor`, logit = gain / ``--temperature``) that Dart reads as ``tichu-actor=`` /
``grand-actor=``. Validation (whole matches held out) reports the calibration per opponent.

  rl/.venv/bin/python -m rl.ppo.first_out --records='rl/outputs/calls1/records/*.xz' --out-dir=rl/outputs/first_out1
"""

from __future__ import annotations

import argparse
import json
import lzma
import tempfile
from dataclasses import dataclass, fields
from pathlib import Path
from typing import cast, override

import torch
from torch.nn import functional

from rl.common.qnet import QNetwork
from rl.ppo.call_actor import CallActor, save_call_actor
from rl.ppo.call_loop import replay_rows
from rl.ppo.ppo_data import CALL, GRAND, PpoRows, load

EXTERNAL = ("tichubot", "dave-orr")
SEATS = 4
SIGN = torch.tensor([1.0, -1.0, 1.0, -1.0])  # me, left, partner, right: our team or theirs
BONUS = torch.tensor([0.0, 100.0, 200.0])  # by call: none, Tichu, Grand Tichu
KINDS = {"tichu": CALL, "grand": GRAND}
SCALE = 100.0  # points per unit of the rest head
HIDDEN = [256, 128]
BINS = 5  # calibration bins of P(me first)
EPISODE_STRIDE = 10_000_000  # episode offset per records file: every file's matches stay its own
ROUND_STRIDE = 1000  # rounds of a match and decisions of a round, for sort keys


@dataclass
class SeatRounds:
    """One kind's decisions, one per seat and round: inputs, answer, outcome."""

    x: torch.Tensor  # (N, F) call features
    margin: torch.Tensor  # (N,) the heuristic's margin
    called: torch.Tensor  # (N,) float, 1 when the seat called
    known: torch.Tensor  # (N, 4) long, the calls known at the decision (0 none, 1 Tichu, 2 Grand); own: 0
    first: torch.Tensor  # (N,) long, relative seat out first
    rest: torch.Tensor  # (N,) points: us minus them less the bonuses of the known calls and of the own call
    match: torch.Tensor  # (N,) long, unique over all parts
    opponent: torch.Tensor  # (N,) long, index into the opponent names

    def take(self, idx: torch.Tensor) -> SeatRounds:
        """Return the rows ``idx``."""
        return SeatRounds(**{f.name: getattr(self, f.name)[idx] for f in fields(self)})


def join(parts: list[SeatRounds]) -> SeatRounds:
    """Concatenate ``parts``; their matches stay apart."""
    offset, matches = 0, []
    for p in parts:
        matches.append(p.match + offset)
        offset += int(p.match.max()) + 1 if len(p.match) else 0
    out = {f.name: torch.cat([getattr(p, f.name) for p in parts]) for f in fields(SeatRounds)}
    out["match"] = torch.cat(matches)
    return SeatRounds(**out)


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a = p.add_argument
    a("--records", action="append", required=True, help="game records (.jsonl or .jsonl.xz), glob, repeatable")
    a("--out-dir", required=True)
    a("--epochs", type=int, default=40)
    a("--lr", type=float, default=1e-3)
    a("--batch", type=int, default=1024)
    a("--rest-weight", type=float, default=1.0, help="weight of the rest head's squared error (per 100 points)")
    a("--val-share", type=float, default=0.1, help="share of the matches held out")
    a("--patience", type=int, default=5, help="epochs without a better validation loss before stopping")
    a("--temperature", type=float, default=20.0, help="points of gain per logit of the exported actor")
    a("--shards", type=int, default=4)
    a("--seed", type=int, default=1)
    return p.parse_args()


def learner_and_opponent(ais: list[str]) -> tuple[str, str]:
    """Return the learner's spec (the bot of ours) and who it played in a record's ``ais`` (``self``: itself)."""
    ours = [a for a in ais if not a.startswith(EXTERNAL)]
    theirs = [a for a in ais if a.startswith(EXTERNAL)]
    if not ours:
        msg = f"no bot of ours in {ais}"
        raise SystemExit(msg)
    return ours[0], theirs[0].split(":")[0] if theirs else "self"


def split_records(paths: list[Path], into: Path) -> dict[tuple[str, str], Path]:
    """Write the records of ``paths`` into one file per (learner, opponent) in ``into``; return the files."""
    files: dict[tuple[str, str], Path] = {}
    lines: dict[tuple[str, str], list[str]] = {}
    for n, path in enumerate(paths):
        with lzma.open(path, "rt", encoding="utf-8") if path.suffix == ".xz" else path.open(encoding="utf-8") as src:
            for line in src:
                if '"game_record"' not in line:
                    continue
                row = json.loads(line)
                row["episode"] += EPISODE_STRIDE * n
                lines.setdefault(learner_and_opponent(row["ais"]), []).append(json.dumps(row, separators=(",", ":")))
    for key, rows in lines.items():
        files[key] = into / f"part{len(files)}.jsonl"
        files[key].write_text("\n".join(rows) + "\n", encoding="utf-8")
    return files


def seat_rounds(rows: PpoRows, kind: int, opponent: int) -> SeatRounds:
    """Return ``kind``'s decisions of ``rows``, the first of each seat and round, with whether the seat called."""
    calls = rows.calls_of(kind)
    dec = rows.call_rows[calls]
    key = (rows.match[dec] * ROUND_STRIDE + rows.round[dec]) * SEATS + rows.seat[dec]
    order = torch.argsort(key * ROUND_STRIDE + rows.number[dec], stable=True)
    calls, dec, key = calls[order], dec[order], key[order]
    first_of = torch.ones(len(key), dtype=torch.bool)
    first_of[1:] = key[1:] != key[:-1]
    group = torch.cumsum(first_of.long(), 0) - 1
    called = torch.zeros(int(first_of.sum()))
    called.scatter_reduce_(0, group, (rows.chosen[dec] == 1).float(), reduce="amax")
    pick = torch.nonzero(first_of).squeeze(1)
    calls, dec = calls[pick], dec[pick]
    known = rows.calls[dec].clone()
    known[:, 0] = 0  # the seat's own answer is `called`
    first = rows.first[dec]
    every = known.clone()
    every[:, 0] = kind * called.long()  # CALL = 1 (Tichu), GRAND = 2: the BONUS index
    is_first = functional.one_hot(first, SEATS).float()
    bonuses = (BONUS[every] * (is_first * 2 - 1) * SIGN).sum(1)
    return SeatRounds(
        x=torch.cat([rows.s[dec].float(), rows.received[calls].float()], 1),
        margin=rows.margin[calls].float(),
        called=called,
        known=known,
        first=first,
        rest=rows.z[dec] - bonuses,
        match=rows.match[dec],
        opponent=torch.full((len(dec),), opponent),
    )


class FirstOutNet(torch.nn.Module):
    """Who goes out first (4 logits) and the rest (points / ``SCALE``), from the call inputs and the answer."""

    def __init__(self, features: int) -> None:
        """Build the MLP over the call features, the margin and the answer."""
        super().__init__()
        self.mlp = QNetwork(features + 2, HIDDEN, SEATS + 1)

    @override
    def forward(self, x: torch.Tensor, margin: torch.Tensor, called: torch.Tensor) -> torch.Tensor:
        """Return (N, 5): the first-out logits, then the rest."""
        return cast("torch.Tensor", self.mlp(torch.cat([x, margin.unsqueeze(1), called.unsqueeze(1)], 1)))


def value(net: FirstOutNet, d: SeatRounds, kind: int, *, called: bool) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the expected us-minus-them points of the answer ``called``, and P(me first) then."""
    answer = torch.full_like(d.called, float(called))
    out = net(d.x, d.margin, answer)
    p = functional.softmax(out[:, :SEATS], 1)
    calls = d.known.clone()
    calls[:, 0] = kind if called else 0
    bonuses = (BONUS[calls] * (p * 2 - 1) * SIGN).sum(1)
    return torch.add(out[:, SEATS] * SCALE, bonuses), p[:, 0]


@torch.no_grad()
def gain(net: FirstOutNet, d: SeatRounds, kind: int) -> torch.Tensor:
    """Return the expected points of calling minus those of not calling."""
    return value(net, d, kind, called=True)[0] - value(net, d, kind, called=False)[0]


def loss_of(net: FirstOutNet, d: SeatRounds, rest_weight: float) -> torch.Tensor:
    """Return the first-out cross-entropy plus the weighted squared error of the rest."""
    out = net(d.x, d.margin, d.called)
    first = functional.cross_entropy(out[:, :SEATS], d.first)
    return first + rest_weight * functional.mse_loss(out[:, SEATS], d.rest / SCALE)


def split(d: SeatRounds, share: float, seed: int) -> tuple[SeatRounds, SeatRounds]:
    """Return (train, validation): whole matches held out."""
    matches = torch.unique(d.match)
    g = torch.Generator().manual_seed(seed)
    held = matches[torch.randperm(len(matches), generator=g)[: max(1, round(share * len(matches)))]]
    val = torch.isin(d.match, held)
    return d.take(torch.nonzero(~val).squeeze(1)), d.take(torch.nonzero(val).squeeze(1))


def train_net(train: SeatRounds, val: SeatRounds, args: argparse.Namespace) -> FirstOutNet:
    """Fit a first-out net; keep the epoch with the best validation loss."""
    torch.manual_seed(args.seed)
    net = FirstOutNet(train.x.shape[1])
    opt = torch.optim.Adam(net.parameters(), lr=args.lr)
    best, best_state, waited = float("inf"), None, 0
    for epoch in range(args.epochs):
        net.train()
        order = torch.randperm(len(train.first))
        for i in range(0, len(order), args.batch):
            loss = loss_of(net, train.take(order[i : i + args.batch]), args.rest_weight)
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
        net.eval()
        with torch.no_grad():
            v = float(loss_of(net, val, args.rest_weight))
        print(f"   epoch {epoch}: validation loss {v:.4f}", flush=True)
        if v < best:
            best, waited = v, 0
            best_state = {k: t.clone() for k, t in net.state_dict().items()}
        else:
            waited += 1
            if waited >= args.patience:
                break
    if best_state is not None:
        net.load_state_dict(best_state)
    net.eval()
    return net


@torch.no_grad()
def report(net: FirstOutNet, val: SeatRounds, kind: int, names: list[str]) -> dict[str, object]:
    """Return the validation calibration per opponent and how the net's calls differ from the heuristic's."""
    out = net(val.x, val.margin, val.called)
    p = functional.softmax(out[:, :SEATS], 1)[:, 0]
    me_first = (val.first == 0).float()
    g = gain(net, val, kind)
    result: dict[str, object] = {}
    for o, name in enumerate(names):
        mine = val.opponent == o
        if not bool(mine.any()):
            continue
        entry: dict[str, object] = {"seat_rounds": int(mine.sum())}
        for answer, label in ((1.0, "called"), (0.0, "not_called")):
            sel = mine & (val.called == answer)
            if bool(sel.any()):
                entry[label] = {
                    "n": int(sel.sum()),
                    "first_out_rate": round(float(me_first[sel].mean()), 3),
                    "predicted": round(float(p[sel].mean()), 3),
                    "bins": _bins(p[sel], me_first[sel]),
                }
        entry["net_calls"] = round(float((g[mine] > 0).float().mean()), 3)
        entry["heuristic_calls"] = round(float((val.margin[mine] >= 0).float().mean()), 3)
        entry["drawn_calls"] = round(float(val.called[mine].mean()), 3)
        result[name] = entry
    return result


def _bins(p: torch.Tensor, actual: torch.Tensor) -> list[list[float]]:
    """Return [mean predicted, actual rate, count] for ``BINS`` quantile bins of ``p``."""
    order = torch.argsort(p)
    return [
        [round(float(p[chunk].mean()), 3), round(float(actual[chunk].mean()), 3), len(chunk)]
        for chunk in torch.tensor_split(order, BINS)
        if len(chunk)
    ]


def distill(net: FirstOutNet, train: SeatRounds, val: SeatRounds, kind: int, args: argparse.Namespace) -> CallActor:
    """Fit a call actor whose logit is the net's gain of calling over ``--temperature``."""
    targets = gain(net, train, kind) / args.temperature
    val_gain = gain(net, val, kind)
    torch.manual_seed(args.seed)
    actor = CallActor.fresh(margin_weight=0.0)
    opt = torch.optim.Adam(actor.parameters(), lr=args.lr)
    for _ in range(args.epochs):
        order = torch.randperm(len(targets))
        for i in range(0, len(order), args.batch):
            idx = order[i : i + args.batch]
            loss = functional.mse_loss(actor(train.x[idx], train.margin[idx]), targets[idx])
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
    with torch.no_grad():
        logit = actor(val.x, val.margin)
    agree = float(((logit > 0) == (val_gain > 0)).float().mean())
    print(f"   distilled: sign agreement on validation {agree:.3f}", flush=True)
    return actor


def _expand(pattern: str) -> list[Path]:
    """Return the files ``pattern`` (a path with a glob in its last part) names."""
    path = Path(pattern)
    return sorted(path.parent.glob(path.name))


def main() -> None:
    """Replay the records, fit a first-out net per kind, report and export the call actors."""
    args = _parse_args()
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    paths = sorted({p for pattern in args.records for p in _expand(pattern)})
    if not paths:
        msg = f"no records match {args.records}"
        raise SystemExit(msg)
    names: list[str] = []
    data: dict[int, list[SeatRounds]] = {CALL: [], GRAND: []}
    with tempfile.TemporaryDirectory(prefix="first_out_") as td:
        for (learner, opponent), part in split_records(paths, Path(td)).items():
            if opponent not in names:
                names.append(opponent)
            rows = load(replay_rows(part, Path(td) / f"{part.stem}.bin", learner, args.shards))
            for kind, parts in data.items():
                parts.append(seat_rounds(rows, kind, names.index(opponent)))
    summary: dict[str, object] = {"records": [str(p) for p in paths], "opponents": names}
    for label, kind in KINDS.items():
        d = join(data[kind])
        print(f"\n== {label}: {len(d.first)} seat-rounds, called {float(d.called.mean()):.3f}", flush=True)
        train, val = split(d, args.val_share, args.seed)
        net = train_net(train, val, args)
        summary[label] = report(net, val, kind, names)
        print("   " + json.dumps(summary[label]), flush=True)
        torch.save(net.state_dict(), out / f"first_out_{label}.pt")
        save_call_actor(distill(net, train, val, kind, args), out / f"{label}_actor.safetensors")
    (out / "summary.json").write_text(json.dumps(summary, indent=1), encoding="utf-8")
    print(f"\nactors: {out}/tichu_actor.safetensors, {out}/grand_actor.safetensors", flush=True)


if __name__ == "__main__":
    main()
