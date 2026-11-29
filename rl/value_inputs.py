"""Input layouts of the value net (``value_train.py --inputs``).

Every layout is built from a row's state features ``s`` (the player to move's
view, Dart ``encodeStateFeatures``) and true holders ``h`` (56 cards: -1 mine
or played, 0 left, 1 partner, 2 right). Only ``base`` is in Dart so far.

  base     state features + one-hot holders (Dart ``encodeValueFeatures``, 541)
  hands    base + per-hand rank counts, specials and card count
  combos   base + per-hand structure (:func:`hand_structure`) of all four hands
  seats    four hand bitmaps by seat + public state + per-hand structure
  summary  seats without the hand bitmaps: per-hand structure + public state

Card slots: suit * 13 + rank - 2 for the normal cards (2..A), then Mah Jong,
Dog, Phoenix, Dragon (52..55).
"""

from __future__ import annotations

import torch
from torch.nn import functional

LAYOUTS = ("base", "hands", "combos", "seats", "summary")

HAND = slice(0, 56)
PLAYED = slice(56, 112)
TRICK = slice(129, 149)
SEATS = slice(149, 176)  # left, partner, right: 9 each (count, calls, finish, points, ...)
SELF = slice(176, 191)  # own count, calls, points, finish count, match score context
MAHJONG, DOG, PHOENIX, DRAGON = 52, 53, 54, 55
STRAIGHT = 5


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
    """Per-hand structure of (N, 56) card bitmaps: (N, 31).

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
    flush = torch.stack([_longest_run(suits[:, k]) for k in range(4)], 1).amax(1)
    pairs = (counts >= 2).float()
    singles = ((counts == 1) & ~in_straight[:, 1:]).float().sum(1)
    singles += hand[:, MAHJONG] * (~in_straight[:, 0]).float() + hand[:, DOG] + hand[:, DRAGON]
    top = torch.where(counts > 0, torch.arange(2, 15, device=hand.device).float(), 0.0).amax(1)
    full_house = ((counts >= 3).any(1) & (pairs.sum(1) >= 2)).float()
    return torch.cat(
        [
            counts / 4,
            hand[:, 52:],
            torch.stack(
                [
                    hand.sum(1) / 14,
                    pairs.sum(1) / 7,
                    (counts >= 3).float().sum(1) / 4,
                    (counts == 4).float().sum(1),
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


def build(s: torch.Tensor, h: torch.Tensor, layout: str) -> torch.Tensor:
    """Return the ``layout`` inputs of float state features ``s`` and holders ``h``."""
    onehot = functional.one_hot(h.long().clamp_min(0), 3).float() * (h >= 0).unsqueeze(-1).float()
    hands = [s[:, HAND], *(onehot[:, :, k] for k in range(3))]  # mine, left, partner, right
    if layout == "base":
        return torch.cat([s, onehot.reshape(len(h), -1)], 1)
    if layout == "hands":
        extra = [torch.cat([x[:, :52].reshape(-1, 4, 13).sum(1) / 4, x[:, 52:], x.sum(1, keepdim=True) / 14], 1)
                 for x in hands]
        return torch.cat([s, onehot.reshape(len(h), -1), *extra], 1)
    structure = [hand_structure(x) for x in hands]
    if layout == "combos":
        return torch.cat([s, onehot.reshape(len(h), -1), *structure], 1)
    public = [s[:, PLAYED], s[:, TRICK], s[:, SEATS], s[:, SELF]]
    if layout == "seats":
        return torch.cat([*hands, *public, *structure], 1)
    if layout == "summary":
        return torch.cat([*public, *structure], 1)
    msg = f"unknown input layout {layout!r}"
    raise ValueError(msg)
