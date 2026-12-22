#!/usr/bin/env python3
r"""Value schupf passes with the value net, which sees all four hands: under a millisecond a pass, no playout.

A pass is worth what the round is worth once everyone has passed: the card difference, the calls already made,
and the Tichus still to come. Those the value net does not know; a seat that will go out first with probability p
gains about max(0, 2p - 1) Tichus.

Written as rows for ``schupf_net_tune --values``: random deals, every seat passes with the net, and several
passes of each seat, drawn from the net, are valued with the others' passes unchanged. Against playouts of the
same passes the values have slope 1 and an eighth of the variance.

  rl/.venv/bin/python -m rl.schupf_calls.schupf_value --net=NET --deals=20000 --seed=1 --output=values/1.npz
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, cast

import numpy as np
import torch
from torch.nn import functional

from rl.common.qnet import QNetwork, load_mlp
from rl.ppo.critic import first_out, load_critic, round_value
from rl.schupf_calls.schupf_net_train import DECK, RANKS, SLOTS, SUITS, features, picks
from rl.value import value_inputs as vi

if TYPE_CHECKING:
    from rl.value.value_transformer import CardTransformer

SEATS = 4
TICHU = 100.0
GRAND = 2
EIGHT = 8  # cards at the Grand Tichu decision
GRAND_STRENGTH = 5
CHUNK = 256  # deals valued at once
# State features of a lead with every card still held (own block, then left, partner, right).
LEAD = 129
CAN_CALL = 179
OWN_CALLS = 177  # Tichu, Grand Tichu
SEAT_CALLS = (154, 163, 172)
OWN_COUNT, SEAT_COUNTS = 176, (149, 158, 167)
HAS_BOMB = 184
UNSEEN_BOMB = 190
TO_TARGET = slice(188, 190)
OUR_SIDE = torch.tensor([1.0, -1.0, 1.0, -1.0])


@dataclass(frozen=True)
class Worth:
    """What a deal is worth to seat 0's team: points with the calls made, and the Tichus still to come."""

    points: torch.Tensor
    tichus: torch.Tensor

    def total(self, tichu_weight: float) -> torch.Tensor:
        """Return points, a coming Tichu counted with ``tichu_weight`` of its bonus."""
        return self.points + tichu_weight * self.tichus


def exchange(hands: torch.Tensor, passes: torch.Tensor) -> torch.Tensor:
    """Return the four hands [n, 4, 56] (bitmaps, by seat) after ``passes`` [n, 4, 3] (to left, partner, right)."""
    out = hands.clone()
    out.scatter_(2, passes, 0.0)
    for slot in range(passes.shape[2]):
        given = functional.one_hot(passes[:, :, slot], DECK).to(out.dtype)
        out += given.roll(slot + 1, 1)
    return out


def lead_state(hands: torch.Tensor, calls: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the value net's state and holders for seat 0 leading the round (``calls`` [n, 4]: 0, 1, 2 = Grand)."""
    n = len(hands)
    s = torch.zeros(n, vi.SELF.stop)
    s[:, vi.HAND] = hands[:, 0]
    s[:, LEAD] = 1
    for column in (OWN_COUNT, *SEAT_COUNTS):
        s[:, column] = 1
    s[:, CAN_CALL] = (calls[:, 0] == 0).float()
    for seat, column in enumerate((OWN_CALLS, *SEAT_CALLS)):
        s[:, column] = (calls[:, seat] == 1).float()
        s[:, column + 1] = (calls[:, seat] == GRAND).float()
    structure = vi.hand_structure(hands[:, 0])
    s[:, HAS_BOMB] = ((structure[:, 20] > 0) | (structure[:, 21] > 0)).float()
    s[:, UNSEEN_BOMB] = 1
    s[:, TO_TARGET] = 1
    holders = hands[:, 1:].argmax(1).to(torch.int8)
    holders[hands[:, 0] > 0] = -1
    return s, holders


class SchupfValue:
    """The value net on the hands after the schupf."""

    def __init__(self, net: CardTransformer, scale: float) -> None:
        """Take a net of :func:`load_critic`."""
        self.net, self.scale = net.eval(), scale

    @torch.no_grad()
    def worth(self, hands: torch.Tensor, calls: torch.Tensor) -> Worth:
        """Value the hands [n, 4, 56] after the schupf, for seats 0 and 2."""
        lead = hands[:, :, vi.MAHJONG].argmax(1)
        turned = (lead[:, None] + torch.arange(SEATS)) % SEATS
        rows = torch.arange(len(hands))[:, None]
        s, h = lead_state(hands[rows, turned], calls[rows, turned])
        out = cast("torch.Tensor", self.net(s, h))
        none = torch.full((len(hands),), -1)
        first = first_out(functional.softmax(out[:, : out.shape[1] // 2], 1))
        coming = TICHU * (2 * first - 1).clamp_min(0) * (calls[rows, turned] == 0)
        sign = OUR_SIDE[lead]
        return Worth(
            sign * round_value(out, self.scale, calls[rows, turned], none),
            sign * (coming * OUR_SIDE).sum(1),
        )


def grand_calls(dealt: torch.Tensor) -> torch.Tensor:
    """Return who calls Grand Tichu [n, 4] on the first eight cards of ``dealt`` [n, 4, 14] (GRAND or 0).

    The hand-written rule (Dart ``DefaultTichuCallStrategy``); a team calls it once.
    """
    eight = torch.zeros(*dealt.shape[:2], DECK).scatter_(2, dealt[:, :, :EIGHT], 1.0)
    count = eight[:, :, : SUITS * RANKS].view(len(dealt), SEATS, SUITS, RANKS).sum(2)
    strength = (
        3 * (eight[:, :, vi.DRAGON] + eight[:, :, vi.PHOENIX])
        + count[:, :, 12]
        + count[:, :, 10:12].sum(2) / 3
        + 2 * (count == SUITS).sum(2)
        - eight[:, :, vi.DOG]
    )
    call = strength >= GRAND_STRENGTH
    call[:, 2:] &= ~call[:, :2]
    return GRAND * call.long()


def card_scores(net: QNetwork, cards: torch.Tensor, calls: torch.Tensor) -> torch.Tensor:
    """Return the net's scores [n, 3, 14] of each hand's cards per slot (``calls`` from the hand's seat on)."""
    out = net.forward(features(cards, (calls > 0).float())).view(-1, SLOTS, DECK)
    return out.gather(2, cards[:, None].expand(-1, SLOTS, -1))


def draw(scores: torch.Tensor, count: int, temperature: float) -> torch.Tensor:
    """Return ``count`` passes [n, count, 3] (positions in the hand): the likeliest first, the others drawn."""
    wide = scores[:, None].expand(-1, count, -1, -1) / temperature
    noise = -torch.log(-torch.log(torch.rand(wide.shape).clamp(1e-9, 1 - 1e-7)))
    noise[:, 0] = 0
    return picks((wide + noise).reshape(-1, *scores.shape[1:])).view(-1, count, SLOTS)


@torch.no_grad()
def rows(net: QNetwork, value: SchupfValue, deals: int, count: int, temperature: float) -> dict[str, torch.Tensor]:
    """Value ``count`` passes of every seat of ``deals`` random deals."""
    dealt = torch.rand(deals, DECK).argsort(1).view(deals, SEATS, -1)
    calls = grand_calls(dealt)
    cards = dealt.sort(2).values
    hands = torch.zeros(deals, SEATS, DECK).scatter_(2, cards, 1.0)
    turned = (torch.arange(SEATS)[:, None] + torch.arange(SEATS)) % SEATS  # [seat, relative seat]
    seen = calls[:, turned].reshape(-1, SEATS)  # [deal * seat, relative seat]
    hand = cards.reshape(-1, cards.shape[2])
    tried = draw(card_scores(net, hand, seen), count, temperature)
    given = hand[:, None].expand(-1, count, -1).gather(2, tried).view(deals, SEATS, count, SLOTS)
    passes = given[:, :, 0]  # each seat's own pass
    points = torch.empty(deals, SEATS, count)
    for seat in range(SEATS):
        each = passes[:, None].repeat(1, count, 1, 1)
        each[:, :, seat] = given[:, seat]
        after = exchange(hands[:, None].expand(-1, count, -1, -1).reshape(-1, SEATS, DECK), each.view(-1, SEATS, SLOTS))
        worth = value.worth(after, calls[:, None].expand(-1, count, -1).reshape(-1, SEATS))
        points[:, seat] = worth.total(1.0).view(deals, count) * (1 - 2 * (seat % 2))
    return {
        "cards": hand.to(torch.int8),
        "called": (seen > 0).to(torch.int8),
        "passes": tried.to(torch.int8),
        "points": points.view(-1, count),
    }


def main() -> None:
    """Parse the arguments and write one file of rows."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--net", type=Path, required=True)
    p.add_argument("--value-net", type=Path, default=Path("assets/bots/tichu_value_v1.safetensors"))
    p.add_argument("--deals", type=int, default=20000)
    p.add_argument("--candidates", type=int, default=8)
    p.add_argument("--temperature", type=float, default=1.5)
    p.add_argument("--seed", type=int, required=True)
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    torch.manual_seed(args.seed)
    net = load_mlp(args.net).eval()
    value = SchupfValue(*load_critic(args.value_net))
    parts = [
        rows(net, value, min(CHUNK, args.deals - at), args.candidates, args.temperature)
        for at in range(0, args.deals, CHUNK)
    ]
    tmp = args.output.with_suffix(".tmp.npz")
    np.savez_compressed(tmp, **{k: torch.cat([part[k] for part in parts]).numpy() for k in parts[0]})
    tmp.replace(args.output)


if __name__ == "__main__":
    main()
