#!/usr/bin/env python3
"""Report what the bots pass in the schupf and what it does to every hand.

Reads bc-jsonl written with ``--skip-play-rows`` (schupf rows with all four hands, Tichu call rows).

  rl/.venv/bin/python rl/schupf_report.py rl/outputs/calls_v8/cf_*.jsonl
"""

from __future__ import annotations

import collections
import json
import pathlib
import sys
from dataclasses import dataclass, field
from typing import Any

# Card slots: color*13 + (rank-2) for 2..A, 52 Mah Jong, 53 Dog, 54 Phoenix, 55 Dragon.
NORMAL = 52
MJ, DOG, PH, DR = 52, 53, 54, 55
ACE = 14
BOMB = 4
PAIR = 2
MIN_STRAIGHT = 5
PLAYERS = 4
SPECIALS = (("Dragon", DR), ("Phoenix", PH), ("Dog", DOG), ("MahJong", MJ))


def rank(slot: int) -> int:
    """Return 2..14 for normal cards, Mah Jong 1, Dog 0, Phoenix 15, Dragon 16."""
    if slot < NORMAL:
        return slot % 13 + 2
    return {MJ: 1, DOG: 0, PH: 15, DR: 16}[slot]


def suit(slot: int) -> int:
    """Return the suit 0..3 (-1 for specials)."""
    return slot // 13 if slot < NORMAL else -1


def counts(hand: list[int]) -> collections.Counter[int]:
    """Count the normal cards per rank."""
    return collections.Counter(rank(s) for s in hand if s < NORMAL)


def quads(hand: list[int]) -> set[int]:
    """Return the ranks held four times."""
    return {r for r, k in counts(hand).items() if k == BOMB}


def straight_flushes(hand: list[int]) -> int:
    """Count the suits with a run of five or more."""
    n = 0
    for su in range(4):
        rs = sorted({rank(s) for s in hand if s < NORMAL and suit(s) == su})
        run = best = 0
        prev = None
        for r in rs:
            run = run + 1 if prev is not None and r == prev + 1 else 1
            prev = r
            best = max(best, run)
        n += best >= MIN_STRAIGHT
    return n


def bombs(hand: list[int]) -> int:
    """Count the bombs (quads and straight flushes)."""
    return len(quads(hand)) + straight_flushes(hand)


def longest_straight(hand: list[int]) -> int:
    """Return the longest straight (Mah Jong = 1, Phoenix fills one gap), 0 below five."""
    rs = {rank(s) for s in hand if s < NORMAL or s == MJ}
    ph = PH in hand
    best = 0
    for start in range(1, ACE + 1):
        if start not in rs and not ph:
            continue
        gap = ph
        length = 0
        r = start
        while r <= ACE:
            if r in rs:
                length += 1
            elif gap:
                gap = False
                length += 1
            else:
                break
            r += 1
        best = max(best, length)
    return best if best >= MIN_STRAIGHT else 0


def strength_order(hand: list[int]) -> list[int]:
    """Sort the hand strongest first."""
    return sorted(hand, key=lambda s: (rank(s), s), reverse=True)


def pct(a: float, b: float) -> str:
    """Format a share as a percentage ("-" when there is no base)."""
    return f"{100 * a / b:5.1f} %" if b else "   - "


@dataclass
class Tally:
    """The counts the report prints."""

    c: collections.Counter[str] = field(default_factory=collections.Counter)
    partner_rank: collections.defaultdict[str, collections.Counter[int | str]] = field(
        default_factory=lambda: collections.defaultdict(collections.Counter)
    )
    opp_rank: collections.Counter[int] = field(default_factory=collections.Counter)


def _read(
    paths: list[str],
) -> tuple[dict[tuple[Any, ...], list[dict[str, Any]]], dict[tuple[Any, ...], dict[str, Any]]]:
    rounds: dict[tuple[Any, ...], list[dict[str, Any]]] = collections.defaultdict(list)
    calls: dict[tuple[Any, ...], dict[str, Any]] = {}
    for p in paths:
        with pathlib.Path(p).open(encoding="utf-8") as fh:
            for line in fh:
                if '"schupf"' in line:
                    r = json.loads(line)
                    rounds[p, r["episode"], r["round"]].append(r)
                elif '"call":"tichu"' in line:
                    r = json.loads(line)
                    calls[p, r["episode"], r["round"], tuple(sorted(r["hand"]))] = r
    return rounds, calls


@dataclass
class Exchange:
    """One round's schupf: each player's neighbours, received cards and hand after."""

    nbr: dict[int, list[dict[str, Any]]]  # id(row) -> [left, partner, right] rows
    received: dict[int, list[tuple[int, str]]]  # id(row) -> (card, from L/P/R)
    post: dict[int, list[int]]  # id(row) -> hand after the exchange


def _exchange(rows: list[dict[str, Any]]) -> Exchange | None:
    by_hand = {tuple(sorted(r["hand"])): r for r in rows}
    try:
        # oracle = [left, partner, right] hands before the exchange
        nbr = {id(r): [by_hand[tuple(sorted(h))] for h in r["oracle"]] for r in rows}
    except KeyError:
        return None
    received: dict[int, list[tuple[int, str]]] = {id(r): [] for r in rows}
    for r in rows:
        left, partner, right = nbr[id(r)]
        received[id(left)].append((r["left"], "R"))  # I am left's right neighbour
        received[id(partner)].append((r["partner"], "P"))
        received[id(right)].append((r["right"], "L"))
    post = {
        id(r): [s for s in r["hand"] if s not in {r["left"], r["partner"], r["right"]}]
        + [x for x, _ in received[id(r)]]
        for r in rows
    }
    return Exchange(nbr, received, post)


def _tally_pass(t: Tally, r: dict[str, Any], group: str) -> None:
    """Count what goes where: the partner card's strength, opponent ranks, specials, aces."""
    hand, pr = r["hand"], r["partner"]
    c = t.c
    c["schupfs"] += 1
    c[f"g_{group}"] += 1
    pos = strength_order(hand).index(pr)
    t.partner_rank[group][pos + 1 if rank(pr) else "Dog"] += 1
    if r["context"][2] > 0:  # [grand, tichu] x me, partner, ...: the partner called Grand
        t.partner_rank["partner_grand"][pos + 1 if rank(pr) else "Dog"] += 1
    for s in (r["left"], r["right"]):
        t.opp_rank[rank(s)] += 1
    for name, slot in SPECIALS:
        if slot in hand:
            c[f"held_{name}"] += 1
            if pr == slot:
                c[f"{name}_to_partner"] += 1
            elif slot in {r["left"], r["right"]}:
                c[f"{name}_to_opp"] += 1
    aces = [s for s in hand if s < NORMAL and rank(s) == ACE]
    if aces:
        c["held_ace"] += 1
        if pr in aces:
            c["ace_to_partner"] += 1


def _tally_own_hand(c: collections.Counter[str], r: dict[str, Any], ex: Exchange) -> None:
    """Count sets and straights split by the pass, and bombs and straights over the exchange."""
    hand = r["hand"]
    cnt = counts(hand)
    kept = [s for s in hand if s not in {r["left"], r["partner"], r["right"]}]
    for s, who in ((r["left"], "opp"), (r["right"], "opp"), (r["partner"], "partner")):
        if s < NORMAL and cnt[rank(s)] >= PAIR:
            c[f"split_set_{who}"] += 1
        if s < NORMAL and cnt[rank(s)] == BOMB:
            c["split_own_bomb"] += 1
    s0, sk = longest_straight(hand), longest_straight(kept)
    if s0 and not sk:
        c["broke_own_straight"] += 1
    elif s0 and sk < s0:
        c["shortened_own_straight"] += 1
    if s0:
        c["had_straight"] += 1
    _tally_gains(c, r, ex, kept)


def _tally_gains(c: collections.Counter[str], r: dict[str, Any], ex: Exchange, kept: list[int]) -> None:
    """Count bombs and straights gained or lost over the exchange."""
    hand, ph = r["hand"], ex.post[id(r)]
    s0, s1 = longest_straight(hand), longest_straight(ph)
    b1, bk = bombs(ph), bombs(kept)
    c["bombs_before"] += bombs(hand)
    c["bombs_after"] += b1
    if b1 > bk:
        c["received_bomb"] += 1
        for x, w in ex.received[id(r)]:
            if bombs([*kept, x]) > bk:
                c[f"bomb_completed_by_{'partner' if w == 'P' else 'opponent'}"] += 1
    if s1 and not s0:
        c["straight_built"] += 1
    if s0 and not s1:
        c["straight_lost"] += 1


def _tally_receivers(c: collections.Counter[str], r: dict[str, Any], ex: Exchange) -> None:
    """Count what the pass does to its receivers: bombs, pairs, longer straights."""
    left, partner, right = ex.nbr[id(r)]
    for s, recv, who in ((r["left"], left, "opp"), (r["right"], right, "opp"), (r["partner"], partner, "partner")):
        rp = ex.post[id(recv)]
        without = [x for x in rp if x != s]
        if bombs(rp) > bombs(without):
            c[f"gave_bomb_{who}"] += 1
        if s < NORMAL and counts(without)[rank(s)] >= 1:
            c[f"gave_pair_{who}"] += 1
        if longest_straight(rp) > longest_straight(without):
            c[f"gave_straight_{who}"] += 1


def _tally(paths: list[str]) -> Tally:
    rounds, calls = _read(paths)
    t = Tally()
    for key, rows in rounds.items():
        if len(rows) != PLAYERS:
            continue
        ex = _exchange(rows)
        if ex is None:
            continue
        for r in rows:
            called = calls.get((*key, tuple(sorted(ex.post[id(r)]))))
            group = "unknown" if called is None else "caller" if called["called"] else "no_call"
            _tally_pass(t, r, group)
            _tally_own_hand(t.c, r, ex)
            _tally_receivers(t.c, r, ex)
    return t


def _print_passes(t: Tally) -> None:
    c, n = t.c, t.c["schupfs"]
    print(
        f"{n} schupf decisions ({c['g_caller']} by players who then call Tichu at the first card, "
        f"{c['g_no_call']} who do not, {c['g_unknown']} already called / Grand)\n"
    )
    print("TO THE PARTNER: position of the passed card in the passer's strength order (1 = strongest)")
    labels = {
        "caller": "passer then calls Tichu",
        "no_call": "passer does not call",
        "unknown": "passer had called before",
        "partner_grand": "partner called Grand Tichu",
    }
    for g, label in labels.items():
        tot = sum(t.partner_rank[g].values())
        if not tot:
            continue
        row = "  ".join(
            f"{k}:{100 * v / tot:4.1f}%"
            for k, v in sorted(t.partner_rank[g].items(), key=lambda kv: (isinstance(kv[0], str), kv[0]))
        )
        print(f"  {label:28s} (n={tot:6d})  {row}")
    print("\nSPECIAL CARDS (share of the times the passer held it)")
    for name, _ in SPECIALS:
        h = c[f"held_{name}"]
        print(
            f"  {name:8s} to partner {pct(c[name + '_to_partner'], h)}   to an opponent {pct(c[name + '_to_opp'], h)}"
        )
    print(f"  Ace      to partner {pct(c['ace_to_partner'], c['held_ace'])} (when holding one)")
    tot = sum(t.opp_rank.values())
    print("\nTO THE OPPONENTS: rank of the passed card (0 Dog, 1 Mah Jong, 2..14, 15 Ph, 16 Dr)")
    print("  " + "  ".join(f"{k}:{100 * v / tot:.1f}%" for k, v in sorted(t.opp_rank.items())))


def _print_hands(c: collections.Counter[str]) -> None:
    n = c["schupfs"]
    print("\nOWN HAND")
    print(
        f"  passes that split a pair/triple: to opponents {pct(c['split_set_opp'], 2 * n)} of opponent passes, "
        f"to partner {pct(c['split_set_partner'], n)}"
    )
    print(f"  passes that break up an own bomb: {c['split_own_bomb']} of {3 * n}")
    print(
        f"  straight (>= 5) before the exchange: {pct(c['had_straight'], n)} of hands; destroyed by the pass: "
        f"{pct(c['broke_own_straight'], c['had_straight'])} of those, shortened "
        f"{pct(c['shortened_own_straight'], c['had_straight'])}"
    )
    print(
        f"  straight built by the received cards: {pct(c['straight_built'], n)} of hands; "
        f"straight lost over the exchange: {pct(c['straight_lost'], n)}"
    )
    print(
        f"  bombs per hand before {c['bombs_before'] / n:.3f}, after {c['bombs_after'] / n:.3f}; "
        f"a received card completes a bomb in {pct(c['received_bomb'], n)} of hands"
        f" (by partner {c['bomb_completed_by_partner']}, by an opponent {c['bomb_completed_by_opponent']})"
    )
    print("\nWHAT OUR PASS DOES TO THE RECEIVER (share of passes)")
    for who, den in (("opp", 2 * n), ("partner", n)):
        print(
            f"  to {'opponents' if who == 'opp' else 'partner  '}: completes a bomb {pct(c['gave_bomb_' + who], den)}, "
            f"makes a pair (or more) {pct(c['gave_pair_' + who], den)}, "
            f"lengthens a straight >= 5 {pct(c['gave_straight_' + who], den)}"
        )


def main(paths: list[str]) -> None:
    """Print the report for the bc-jsonl files ``paths``."""
    t = _tally(paths)
    _print_passes(t)
    _print_hands(t.c)


if __name__ == "__main__":
    main(sys.argv[1:])
