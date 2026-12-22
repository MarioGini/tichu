#!/usr/bin/env python3
"""Play-style profile of a bot (team 0): passing, overtaking, control cards, leads, bombs, outcomes.

Streams ``headless --format=bc-jsonl --describe``.

  rl/.venv/bin/python -m rl.eval.style_report --matches=400 --b="" \
      --a="--nn-policy=assets/bots/tichu_q_ppo3.safetensors"
  # --self: all four seats play side A
"""

from __future__ import annotations

import argparse
import collections
import json
import math
import shlex
import subprocess
import threading
from dataclasses import dataclass, field
from typing import Any

from rl.common.headless_runner import headless_command_prefix

RANKS = {"Dog": 0, "1": 1, "T": 10, "J": 11, "Q": 12, "K": 13, "A": 14, "Ph": 15, "Dr": 16}
CONTROL = {"A", "Dr", "Ph"}
SMALL_SHAPES = {0: "pass", 1: "single", 2: "pair", 3: "triple"}
PAIR, BOMB, FULL_HOUSE = 2, 4, 5
KING, ACE = 13, 14
EARLY, MID = 10, 5  # hand sizes: early >= 10 cards, mid 5-9, late <= 4
SHORT = 2  # a partner with this many cards or fewer is short
PLAYERS = 4


def rank(tok: str) -> int:
    """Return the rank of a card token."""
    return RANKS[tok] if tok in RANKS else int(tok)


def toks(s: str) -> list[str]:
    """Split a card string into tokens."""
    return s.split() if s else []


def shape(cards: list[str]) -> str:
    """Guess the combination type from rank tokens (colors are not logged)."""
    n = len(cards)
    if n in SMALL_SHAPES:
        return SMALL_SHAPES[n]
    c = collections.Counter(t for t in cards if t != "Ph")
    if n == BOMB and len(c) == 1 and "Ph" not in cards:
        return "bomb4"
    if n == FULL_HOUSE and sorted(c.values()) in ([2, 3], [1, 3], [2, 2]) and len(c) == PAIR:
        return "fullhouse"
    if n >= BOMB and n % 2 == 0 and all(v <= PAIR for v in c.values()) and len(c) * 2 >= n - 1 and len(c) < n - 1:
        return "pairseq"
    return "straight"


def _bucket(n: int) -> str:
    return "early" if n >= EARLY else ("mid" if n >= MID else "late")


@dataclass
class Stats:
    """Counters of one side's decisions and rounds."""

    c: collections.Counter[str] = field(default_factory=collections.Counter)
    lead_shapes: collections.Counter[str] = field(default_factory=collections.Counter)
    lock: threading.Lock = field(default_factory=threading.Lock)

    def ratio(self, num: str, den: str) -> float:
        """Return 100 * num / den (nan without a base)."""
        return 100.0 * self.c[num] / self.c[den] if self.c[den] else float("nan")

    def decision(self, d: dict[str, Any], chosen: str) -> None:
        """Count one decision ``d`` with the chosen action."""
        c = self.c
        hand = toks(d["hand"])
        can_pass = "pass" in d["acts"]
        played = toks(chosen) if chosen != "pass" else []
        c["decisions"] += 1
        if played:
            self._play(d, hand, played)
        if len(hand) >= EARLY:
            c["decisions_early"] += 1
        if not can_pass and d["trick_type"] in {"empty", "none"}:
            self._lead(d, hand, played)
        elif can_pass:  # else a forced play (wish)
            self._follow(d, hand, chosen, played)

    def _play(self, d: dict[str, Any], hand: list[str], played: list[str]) -> None:
        c = self.c
        hcount = collections.Counter(hand)
        # Breaking a set: fewer cards of a rank played than held.
        for r, k in collections.Counter(played).items():
            if r != "Ph" and hcount[r] > k and hcount[r] >= PAIR:
                c["broke_set"] += 1
                break
        c["plays"] += 1
        if hcount and any(v == BOMB for r, v in hcount.items() if r != "Ph"):
            c["plays_holding_bomb"] += 1
        if shape(played) == "bomb4":
            c["bombs"] += 1
            c[f"bombs_{_bucket(len(hand))}"] += 1
            if d["winner"] == "P":
                c["bombs_on_partner"] += 1
        if len(hand) >= EARLY and any(t in CONTROL for t in played):
            c["control_spent_early"] += 1
        if any(t in CONTROL for t in played):
            c["control_spent"] += 1

    def _lead(self, d: dict[str, Any], hand: list[str], played: list[str]) -> None:
        c = self.c
        c["leads"] += 1
        s = shape(played)
        self.lead_shapes[s] += 1
        c["lead_cards"] += len(played)
        if s == "single":
            c["lead_single"] += 1
            c["lead_single_rank"] += rank(played[0])
            if rank(played[0]) >= KING:
                c["lead_single_high"] += 1
        if "Dog" in played:
            c["lead_dog"] += 1
        if "Dog" in hand:
            c["lead_holding_dog"] += 1
        self._lead_vs_short(d["counts"], hand, played, s)

    def _lead_vs_short(self, counts: list[int], hand: list[str], played: list[str], s: str) -> None:
        """Count leads against a one-card opponent and to a short partner (counts: L, P, R)."""
        c = self.c
        if 1 in {counts[0], counts[2]}:
            c["lead_vs_one_card_opp"] += 1
            if s == "single":
                c["lead_single_vs_one_card_opp"] += 1
                if rank(played[0]) < ACE:  # a single the one-card opponent can still beat
                    c["lead_low_single_vs_one_card_opp"] += 1
        if 0 < counts[1] <= SHORT:
            c["lead_partner_short"] += 1
            if "Dog" in played:
                c["dog_to_short_partner"] += 1
            if "Dog" in hand:
                c["lead_partner_short_holding_dog"] += 1

    def _follow(self, d: dict[str, Any], hand: list[str], chosen: str, played: list[str]) -> None:
        c = self.c
        c["follow"] += 1
        plays = [a for a in d["acts"] if a != "pass"]
        if not plays:
            c["follow_forced_pass"] += 1
            return
        bucket = _bucket(len(hand))
        who = "partner" if d["winner"] == "P" else "opp"
        partner_tichu = "P" in d["calls"] and who == "partner"
        c["follow_could_play"] += 1
        c[f"follow_could_play_{bucket}"] += 1
        c[f"follow_could_play_{who}"] += 1
        if chosen == "pass":
            c["pass_could_play"] += 1
            c[f"pass_could_play_{bucket}"] += 1
            c[f"pass_could_play_{who}"] += 1
            if partner_tichu:
                c["pass_partner_tichu"] += 1
        else:
            if partner_tichu:
                c["overtake_partner_tichu"] += 1
            if d["trick_type"] == "single" and len(played) == 1:
                self._single_beat(d, plays, played[0], who)
            if len(played) == len(hand):
                c["play_out"] += 1
        if partner_tichu:
            c["follow_partner_tichu"] += 1

    def _single_beat(self, d: dict[str, Any], plays: list[str], card: str, who: str) -> None:
        """Count whether a single was beaten with the cheapest single."""
        c = self.c
        singles = sorted(rank(a) for a in plays if len(toks(a)) == 1)
        c[f"single_beats_{who}"] += 1
        if singles and rank(card) == singles[0]:
            c[f"single_cheapest_{who}"] += 1
        c[f"single_overkill_{who}"] += rank(card) - (singles[0] if singles else rank(card))
        if card in CONTROL and int(d["trick_points"]) <= 0 and who == "opp":
            c["control_on_pointless_single"] += 1

    def round_end(self, r: dict[str, Any], team: int) -> None:
        """Count one finished round from ``team``'s side."""
        c = self.c
        c["rounds"] += 1
        own = r["team_one_round"] if team == 0 else r["team_two_round"]
        opp = r["team_two_round"] if team == 0 else r["team_one_round"]
        c["round_diff"] += own - opp
        ft = r.get("finish_teams", [])
        if ft and ft[0] == team:
            c["first_out"] += 1
        if ft[:2] == [team, team]:
            c["double_win"] += 1
        if ft[:2] == [1 - team, 1 - team]:
            c["double_lost"] += 1
        if len(ft) == PLAYERS and ft[-1] == team:
            c["last_out"] += 1
        tp = r.get("trick_points_by_seat")
        if tp:
            c["trick_points"] += tp[team] + tp[team + 2]
        for t, kind, ok, *_ in r.get("calls", []):
            if t == team:
                c[f"call_{kind}"] += 1
                c[f"call_{kind}_ok"] += int(ok)

    def summary(self) -> dict[str, float]:
        """Return the style metrics."""
        c = self.c
        rounds = max(1, c["rounds"])
        total_leads = max(1, sum(self.lead_shapes.values()))
        ent = -sum(v / total_leads * math.log2(v / total_leads) for v in self.lead_shapes.values() if v)
        out = {
            "rounds": c["rounds"],
            "round_diff": c["round_diff"] / rounds,
            "first_out_%": 100 * c["first_out"] / rounds,
            "double_win_%": 100 * c["double_win"] / rounds,
            "double_lost_%": 100 * c["double_lost"] / rounds,
            "last_out_%(player)": 100 * c["last_out"] / rounds,
            "trick_points": c["trick_points"] / rounds,
            "tichu_calls_%": 100 * c["call_tichu"] / rounds,
            "tichu_success_%": 100 * c["call_tichu_ok"] / max(1, c["call_tichu"]),
            "grand_calls_%": 100 * c["call_grandTichu"] / rounds,
            "grand_success_%": 100 * c["call_grandTichu_ok"] / max(1, c["call_grandTichu"]),
            "decisions_per_round": c["decisions"] / rounds,
            "pass_when_could_play_%": self.ratio("pass_could_play", "follow_could_play"),
            "  vs_opponent_trick_%": self.ratio("pass_could_play_opp", "follow_could_play_opp"),
            "  on_partner_trick_%": self.ratio("pass_could_play_partner", "follow_could_play_partner"),
            "  early(>=10 cards)_%": self.ratio("pass_could_play_early", "follow_could_play_early"),
            "  mid(5-9)_%": self.ratio("pass_could_play_mid", "follow_could_play_mid"),
            "  late(<=4)_%": self.ratio("pass_could_play_late", "follow_could_play_late"),
            "overtake_partner_tichu_%": self.ratio("overtake_partner_tichu", "follow_partner_tichu"),
            "cheapest_single_beat_vs_opp_%": self.ratio("single_cheapest_opp", "single_beats_opp"),
            "single_overkill_vs_opp(ranks)": c["single_overkill_opp"] / max(1, c["single_beats_opp"]),
            "control_spent_early_per_round": c["control_spent_early"] / rounds,
            "control_on_pointless_single_per_round": c["control_on_pointless_single"] / rounds,
            "broke_set_%_of_plays": self.ratio("broke_set", "plays"),
            "bombs_per_round": c["bombs"] / rounds,
            "  bombs_early_share_%": self.ratio("bombs_early", "bombs"),
            "  bombs_on_partner_per_100_rounds": 100 * c["bombs_on_partner"] / rounds,
            "lead_cards_avg": c["lead_cards"] / max(1, c["leads"]),
            "lead_single_%": self.ratio("lead_single", "leads"),
            "lead_single_rank_avg": c["lead_single_rank"] / max(1, c["lead_single"]),
            "lead_single_high(K+)_%": self.ratio("lead_single_high", "lead_single"),
            "lead_shape_entropy_bits": ent,
            "lead_single_vs_1card_opp_%": self.ratio("lead_single_vs_one_card_opp", "lead_vs_one_card_opp"),
            "  low_single_vs_1card_opp_%": self.ratio("lead_low_single_vs_one_card_opp", "lead_vs_one_card_opp"),
            "dog_to_short_partner_%": self.ratio("dog_to_short_partner", "lead_partner_short_holding_dog"),
        }
        for s, v in sorted(self.lead_shapes.items()):
            out[f"lead_shape_{s}_%"] = 100 * v / total_leads
        return out


@dataclass(frozen=True)
class Shard:
    """One headless process: its arguments and the side it profiles."""

    binary: list[str]  # headless argv prefix
    args: list[str]
    seed: int
    episodes: int
    team: int
    self_play: bool


def run_shard(shard: Shard, stats: Stats) -> None:
    """Run one shard and add its counts to ``stats``."""
    cmd = [
        *shard.binary,
        f"--seed={shard.seed}",
        f"--episodes={shard.episodes}",
        "--format=bc-jsonl",
        "--describe",
        "--output=/dev/stdout",
        "--epsilon=0",
        *shard.args,
    ]
    local = Stats()
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1 << 20) as p:
        for line in p.stdout or ():
            if '"round_end"' in line[:60]:
                r = json.loads(line)
                local.round_end(r, shard.team)
                if shard.self_play:
                    local.round_end(r, 1 - shard.team)
                continue
            if '"desc"' not in line:
                continue
            d = json.loads(line)
            if not shard.self_play and d.get("team") != shard.team:
                continue
            desc = d["desc"]
            i = d.get("legal_play_chosen_index", -1)
            if 0 <= i < len(desc["acts"]):
                local.decision(desc, desc["acts"][i])
    with stats.lock:
        stats.c.update(local.c)
        stats.lead_shapes.update(local.lead_shapes)


def profile(a: str, b: str | None, matches: int, seed: int, shards: int) -> dict[str, float]:
    """Profile side ``a`` against ``b`` (None: self-play)."""
    binary = headless_command_prefix()
    self_play = b is None
    args = shlex.split(a) + ([] if b is None else ["--mixed", *shlex.split(b)])
    stats = Stats()
    per = math.ceil(matches / shards)
    th = [
        threading.Thread(target=run_shard, args=(Shard(binary, args, seed + 1000 * k, per, 0, self_play), stats))
        for k in range(shards)
    ]
    for t in th:
        t.start()
    for t in th:
        t.join()
    return stats.summary()


def main() -> None:
    """Print the style profile."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--a", default="", help="headless args of the profiled side (team 0)")
    p.add_argument("--b", default="", help="opponent args (--opponent-policy=...); '' = side A's play net")
    p.add_argument("--self", action="store_true", help="all four seats play side A")
    p.add_argument("--matches", type=int, default=200)
    p.add_argument("--seed", type=int, default=5150)
    p.add_argument("--shards", type=int, default=4)
    p.add_argument("--json", action="store_true")
    args = p.parse_args()
    s = profile(args.a, None if args.self else args.b, args.matches, args.seed, args.shards)
    if args.json:
        print(json.dumps(s))
    else:
        for k, v in s.items():
            print(f"{k:42s} {v:8.2f}")


if __name__ == "__main__":
    main()
