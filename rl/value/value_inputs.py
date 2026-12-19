"""Input layouts of the value net (``value_train.py --inputs``).

Every layout is built from a row's state features ``s`` (the player to move's
view, Dart ``encodeStateFeatures``) and true holders ``h`` (56 cards: -1 mine
or played, 0 left, 1 partner, 2 right). Only ``base`` is in Dart so far.

  base     state features + one-hot holders (Dart ``encodeValueFeatures``, 541)
  hands    base + per-hand rank counts, specials and card count
  combos   base + per-hand structure (:func:`hand_structure`) of all four hands
  seats    four hand bitmaps by seat + public state + per-hand structure
  summary  seats without the hand bitmaps: per-hand structure + public state
  settle   summary + the round's settlement worked out (:func:`settlement`)
  settle2  settle + the endgame context (:func:`endgame_context`)
  views    settle + what each other player knows (row column ``o``: their
           unseen, history, received and passed blocks, 3 x 185)
  plays    settle + per hand the fewest plays that empty it and who holds
           the top single, pair and triple (:func:`plays`; row column ``m``)

Card slots: suit * 13 + rank - 2 for the normal cards (2..A), then Mah Jong,
Dog, Phoenix, Dragon (52..55).
"""

from __future__ import annotations

import torch
from torch.nn import functional

LAYOUTS = ("base", "hands", "combos", "seats", "summary", "settle", "settle2", "views", "plays")

HAND = slice(0, 56)
PLAYED = slice(56, 112)
TRICK = slice(129, 149)
SEATS = slice(149, 176)  # left, partner, right: 9 each (count, calls, finish, points, ...)
SELF = slice(176, 191)  # own count, calls, points, finish count, match score context
MAHJONG, DOG, PHOENIX, DRAGON = 52, 53, 54, 55
STRAIGHT = 5
PAIR, TRIPLE, QUAD = 2, 3, 4


def _longest_run(present: torch.Tensor) -> torch.Tensor:
    """Longest run of consecutive ones along dim 1 of a 0/1 (N, R) tensor: (N,)."""
    run = torch.zeros(len(present), device=present.device)
    best = torch.zeros_like(run)
    for i in range(present.shape[1]):
        run = (run + 1) * present[:, i]
        best = torch.maximum(best, run)
    return best


def _runs_through(present: torch.Tensor) -> torch.Tensor:
    """Length of the run of ones through each position (0 where absent) of a 0/1 (N, R) tensor."""
    fwd = torch.zeros_like(present)
    bwd = torch.zeros_like(present)
    run = torch.zeros(len(present), device=present.device)
    for i in range(present.shape[1]):
        run = (run + 1) * present[:, i]
        fwd[:, i] = run
    run = torch.zeros_like(run)
    for i in reversed(range(present.shape[1])):
        run = (run + 1) * present[:, i]
        bwd[:, i] = run
    return (fwd + bwd - 1).clamp_min(0) * present


def _longest_run_with_wild(present: torch.Tensor, wild: torch.Tensor) -> torch.Tensor:
    """Longest run when ``wild`` (N,) rows may fill one gap (the Phoenix in a straight)."""
    plain = torch.zeros(len(present), device=present.device)  # no gap filled yet
    filled = torch.zeros_like(plain)  # one gap filled
    best = torch.zeros_like(plain)
    for i in range(present.shape[1]):
        p = present[:, i]
        filled = torch.where(p > 0, filled + 1, (plain + 1) * wild)
        plain = (plain + 1) * p
        best = torch.maximum(best, torch.maximum(plain, filled))
    return best


def hand_structure(hand: torch.Tensor) -> torch.Tensor:
    """Per-hand structure of (N, 56) card bitmaps: (N, 28).

    Rank counts / 4 (13), the four specials, card count / 14, pairs / 7, triples / 4, four-of-a-kind bombs,
    straight-flush bomb, longest straight / 14 (Phoenix may fill a gap), longest stairs / 7, full house, singles /
    14 (cards that fit neither a pair nor a straight, Dog and Dragon included), high cards / 6 (Aces, Phoenix,
    Dragon), top normal rank / 14.
    """
    suits = hand[:, :52].reshape(-1, 4, 13)
    counts = suits.sum(1)
    phoenix = hand[:, PHOENIX]
    # Mah Jong counts as rank 1 in a straight.
    ranks = torch.cat([hand[:, MAHJONG : MAHJONG + 1], (counts > 0).float()], 1)
    in_straight = _runs_through(ranks) >= STRAIGHT
    flush = _longest_run(suits.reshape(-1, 13)).view(-1, 4).amax(1)  # all four suits in one pass
    pairs = (counts >= PAIR).float()
    singles = ((counts == 1) & ~in_straight[:, 1:]).float().sum(1)
    singles += hand[:, MAHJONG] * (~in_straight[:, 0]).float() + hand[:, DOG] + hand[:, DRAGON]
    top = torch.where(counts > 0, torch.arange(2, 15, device=hand.device).float(), 0.0).amax(1)
    full_house = ((counts >= TRIPLE).any(1) & (pairs.sum(1) >= PAIR)).float()
    return torch.cat(
        [
            counts / 4,
            hand[:, 52:],
            torch.stack(
                [
                    hand.sum(1) / 14,
                    pairs.sum(1) / 7,
                    (counts >= TRIPLE).float().sum(1) / 4,
                    (counts == QUAD).float().sum(1),
                    (flush >= STRAIGHT).float(),
                    _longest_run_with_wild(ranks, phoenix) / 14,
                    _longest_run(pairs) / 7,
                    full_house,
                    singles / 14,
                    (counts[:, 12] + phoenix + hand[:, DRAGON]) / 6,
                    top / 14,
                ],
                1,
            ),
        ],
        1,
    )


def hand_structures(hands: list[torch.Tensor]) -> torch.Tensor:
    """Return :func:`hand_structure` of several (N, 56) hands at once: (N, len(hands), 28)."""
    n = len(hands[0])
    return hand_structure(torch.cat(hands)).view(len(hands), n, -1).transpose(0, 1)


def _card_points() -> torch.Tensor:
    """Card points by slot: 5 for fives, 10 for tens and kings, Dragon 25, Phoenix -25."""
    pts = torch.zeros(56)
    for suit in range(4):
        pts[suit * 13 + 5 - 2] = 5
        pts[suit * 13 + 10 - 2] = 10
        pts[suit * 13 + 13 - 2] = 10
    pts[DRAGON] = 25
    pts[PHOENIX] = -25
    return pts


CARD_POINTS = _card_points()


def settlement(s: torch.Tensor, hands: list[torch.Tensor]) -> torch.Tensor:
    """Apply the round's scoring rule to what is known, from the decider's team (seats: me, left, partner, right).

    Points / 100: won by us and by them, in the current trick, whether we win it, in each hand; who went out first
    (us / them), players out / 4; and for each seat the locked difference (us minus them) if that seat ends last:
    its tricks go to the first player out's team and its hand to its opponents, every other won trick stays, the
    other hands and the current trick are left out. With a flag per seat when it applies (first out known, seat
    still in).
    """
    n = len(s)
    us = torch.tensor([1.0, -1.0, 1.0, -1.0], device=s.device)  # team sign per relative seat
    won = torch.stack([s[:, SELF.start + 4]] + [s[:, SEATS.start + 9 * k + 7] for k in range(3)], 1)
    out = torch.stack([torch.zeros(n, device=s.device)] + [s[:, SEATS.start + 9 * k + 3] for k in range(3)], 1)
    first = torch.stack([torch.zeros(n, device=s.device)] + [s[:, SEATS.start + 9 * k + 4] for k in range(3)], 1)
    pts = CARD_POINTS.to(s.device)
    in_hand = torch.stack([x @ pts for x in hands], 1) / 100
    trick = s[:, TRICK.start + 10] * 50 / 100
    winner = s[:, TRICK.start + 11 : TRICK.start + 15]  # me, left, partner, right
    first_known = first.sum(1, keepdim=True)
    first_team = (first * us).sum(1, keepdim=True)  # +1 us, -1 them, 0 none
    signed_won = won * us
    total = signed_won.sum(1, keepdim=True)
    # seat i last: its tricks move to the first player's team, its hand to its opponents
    if_last = total - signed_won + won * first_team - in_hand * us
    applies = first_known * (1 - out)
    return torch.cat(
        [
            (won * (us > 0)).sum(1, keepdim=True),
            (won * (us < 0)).sum(1, keepdim=True),
            trick.unsqueeze(1),
            (winner * (us > 0)).sum(1, keepdim=True),
            in_hand,
            (first_team > 0).float(),
            (first_team < 0).float(),
            out.sum(1, keepdim=True) / 4,
            if_last * applies,
            applies,
        ],
        1,
    )


CONTEXT = 10


def endgame_context(s: torch.Tensor) -> torch.Tensor:
    """Who is still in and how the trick closes, made explicit: (N, CONTEXT).

    Per seat (me, left, partner, right) still in (4), players in / 4, the next active player after me (left, partner,
    right: 3), whether the trick's winner is out, and the passes still needed to close the trick / 3 (players in
    other than the trick's winner, minus the passes made; 0 on a lead).
    """
    n = len(s)
    out = torch.stack([torch.zeros(n, device=s.device)] + [s[:, SEATS.start + 9 * k + 3] for k in range(3)], 1)
    active = 1 - out
    nxt = torch.zeros(n, 3, device=s.device)
    free = torch.ones(n, device=s.device)
    for k in range(3):  # the first active seat in turn order
        nxt[:, k] = active[:, k + 1] * free
        free *= 1 - active[:, k + 1]
    winner = s[:, TRICK.start + 11 : TRICK.start + 15]
    winner_out = (winner * out).sum(1)
    passes = s[:, TRICK.start + 15] * 3
    lead = s[:, TRICK.start]
    others = active.sum(1) - (winner * active).sum(1)
    needed = ((others - passes).clamp_min(0) * (1 - lead)) / 3
    return torch.cat([active, active.sum(1, keepdim=True) / 4, nxt, winner_out.unsqueeze(1), needed.unsqueeze(1)], 1)


PLAYS = 8  # per hand


def _top_rank(counts: torch.Tensor, phoenix: torch.Tensor, need: int) -> torch.Tensor:
    """Top normal rank (2..14) with ``need`` cards of it, the Phoenix completing one; 0 for none."""
    ok = (counts >= need) | ((counts >= need - 1) & (counts > 0) & (phoenix > 0))
    return torch.where(ok, torch.arange(2, 15, device=counts.device).float(), 0.0).amax(1)


def plays(hands: list[torch.Tensor], m: torch.Tensor) -> torch.Tensor:
    """Per hand (me, left, partner, right) how fast it goes out and what it controls: (N, 4, PLAYS).

    Fewest plays that empty it / 14 and the singles among them / 14 (row column ``m``, Dart ``_minPlays``); its
    top single (Dragon 16, Phoenix 15, Ace 14 ... Mah Jong 1), top pair and top triple rank (the Phoenix completing
    one) / 16; and whether it holds the table's top single, pair and triple (ties: all of them).
    """
    tops = []
    for x in hands:
        counts = x[:, :52].reshape(-1, 4, 13).sum(1)
        ph = x[:, PHOENIX : PHOENIX + 1]
        single = torch.maximum(_top_rank(counts, ph, 1), x[:, MAHJONG])
        single = torch.where(ph[:, 0] > 0, 15.0, single)
        single = torch.where(x[:, DRAGON] > 0, 16.0, single)
        tops.append(torch.stack([single, _top_rank(counts, ph, PAIR), _top_rank(counts, ph, TRIPLE)], 1))
    t = torch.stack(tops, 1)  # (N, 4, 3)
    held = (t > 0) & (t == t.amax(1, keepdim=True))
    return torch.cat([m.float().reshape(-1, 4, 2) / 14, t / 16, held.float()], 2)


def _column(x: torch.Tensor | None, layout: str, column: str) -> torch.Tensor:
    """Return the row column ``x`` a layout needs; raise when the rows lack it."""
    if x is None:
        msg = f"the {layout} layout needs the rows' {column} column"
        raise ValueError(msg)
    return x


def build(
    s: torch.Tensor, h: torch.Tensor, layout: str, views: torch.Tensor | None = None, m: torch.Tensor | None = None
) -> torch.Tensor:
    """Return the ``layout`` inputs of float state features ``s`` and holders ``h``."""
    onehot = functional.one_hot(h.long().clamp_min(0), 3).float() * (h >= 0).unsqueeze(-1).float()
    holders = onehot.reshape(len(h), -1)
    hands = [s[:, HAND], *(onehot[:, :, k] for k in range(3))]  # mine, left, partner, right
    public = [s[:, PLAYED], s[:, TRICK], s[:, SEATS], s[:, SELF]]

    def structure() -> list[torch.Tensor]:
        return list(hand_structures(hands).unbind(1))

    def settled() -> list[torch.Tensor]:
        return [*public, *structure(), settlement(s, hands)]

    parts = {
        "base": lambda: [s, holders],
        "hands": lambda: [
            s,
            holders,
            *(
                torch.cat([x[:, :52].reshape(-1, 4, 13).sum(1) / 4, x[:, 52:], x.sum(1, keepdim=True) / 14], 1)
                for x in hands
            ),
        ],
        "combos": lambda: [s, holders, *structure()],
        "seats": lambda: [*hands, *public, *structure()],
        "summary": lambda: [*public, *structure()],
        "settle": settled,
        "settle2": lambda: [*settled(), endgame_context(s)],
        "plays": lambda: [*settled(), plays(hands, _column(m, layout, "m")).reshape(len(s), -1)],
        "views": lambda: [*settled(), _column(views, layout, "o").float()],
    }
    if layout not in parts:
        msg = f"unknown input layout {layout!r}"
        raise ValueError(msg)
    return torch.cat(parts[layout](), 1)
