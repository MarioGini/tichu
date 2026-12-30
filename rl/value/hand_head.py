#!/usr/bin/env python3
r"""Train the belief net's hand head: it deals the unseen cards as whole hands.

The belief net gives each unseen card's holder on its own, but the cards of a hand go together. The head deals them
one by one, from the specials and Aces down (:data:`ORDER`), and shifts each card's odds by the cards before it:

- the room left in each hand, against what the belief expects of the cards still to come;
- a hidden state, which gets one learned vector per dealt card and holder;
- what each hand already holds around the card (:func:`near`): of its rank, runs above it, high cards;
- a small layer over all three.

The belief net runs once per decision, so a deal costs little (Dart ``HandHead``). Held out it is scored in nats per
card, each given the cards before it. The head goes into a copy of the belief net's file:

  rl/.venv/bin/python -m rl.value.hand_head --data='rl/outputs/belief/rows/*.npz' --tokens=rl/outputs/belief/tokens \
      --belief=rl/outputs/belief/belief.safetensors --output=rl/outputs/belief/belief_hands.safetensors

``--tokens`` keeps what the belief net makes of the rows (4 KB a row).
"""

from __future__ import annotations

import argparse
import time
from pathlib import Path
from typing import cast, override

import numpy as np
import torch
from safetensors import safe_open
from safetensors.torch import load_file, save_file
from torch import nn
from torch.nn import functional

from rl.common.training import Objective, Schedule, fit
from rl.value.belief_transformer import HANDS, HOLDERS, BeliefTransformer, known_holders, load_belief
from rl.value.value_transformer import CARDS, RANKS, SPECIALS, SUITS

SUITED = SUITS * RANKS
# The deal, as card slots: Dragon, Phoenix, Dog, Mahjong, then the Aces, the Kings, ... (slot = suit * 13 + rank).
ORDER = [55, 54, 53, 52, *(suit * RANKS + rank for rank in reversed(range(RANKS)) for suit in range(SUITS))]
# near(): cards of the rank (0-3), ranks in a row above it (0-4), the same in its suit, high cards (0-6).
RUN = 4
GROUPS = (SUITS, RUN + 1, RUN + 1, SUITS + 3)
NEAR = sum(GROUPS)
CARD_MIX, STATE_MIX, MIXED = 24, 16, 32
HAND = 14
BATCH = 1024
EVAL_CHUNK = 2048

type Rows = dict[str, torch.Tensor]


def runs(held: torch.Tensor) -> torch.Tensor:
    """Return the ranks held in a row right before each rank of ``held`` (N, ranks from the Ace down, ...)."""
    out = [torch.zeros_like(held[:, 0])]
    for rank in range(1, RANKS):
        out.append(held[:, rank - 1] * (out[-1] + 1))
    return torch.stack(out, 1)


def near(hot: torch.Tensor) -> torch.Tensor:
    """Return what each hand holds around each card of :data:`ORDER` when it is dealt (N, 56, 3, NEAR), one-hot.

    ``hot`` (N, 56, 3) has a 1 for the holder of each card of ORDER. The special cards have the high cards only.
    """
    n = len(hot)
    ranks = hot[:, SPECIALS:].view(n, RANKS, SUITS, HOLDERS)
    same = ranks.cumsum(2) - ranks
    run = runs((ranks.sum(2) > 0).float())[:, :, None].expand(-1, -1, SUITS, -1)
    high = hot.clone()
    high[:, 2:SPECIALS] = 0  # Dragon, Phoenix and the Aces count
    high[:, SPECIALS + SUITS :] = 0
    counts = [same, run, runs(ranks)]
    suited = [functional.one_hot(x.long().clamp(0, size - 1), size) for x, size in zip(counts, GROUPS, strict=False)]
    around = functional.pad(torch.cat(suited, -1).view(n, SUITED, HOLDERS, -1), (0, 0, 0, 0, SPECIALS, 0))
    return torch.cat([around, functional.one_hot((high.cumsum(1) - high).long(), GROUPS[-1])], -1).float()


def to_come(x: torch.Tensor) -> torch.Tensor:
    """Return for each card of the deal the sum of ``x`` (N, 56, 3) over it and the cards after it."""
    return x.flip(1).cumsum(1).flip(1)


class HandHead(nn.Module):
    """The odds of each card's holder, given the cards dealt before it."""

    def __init__(self, dim: int, hidden: int, mixes: tuple[int, int] = (CARD_MIX, STATE_MIX)) -> None:
        """Build the head for belief tokens of ``dim``, with a state of ``hidden``; it starts as the room rule.

        ``mixes``: how many numbers the small layer reads of a card's token and of the state.
        """
        super().__init__()
        self.mixes = mixes
        self.room = nn.Parameter(torch.ones(HOLDERS))
        self.start = nn.Linear(dim, hidden)
        self.left = nn.Linear(HOLDERS, hidden, bias=False)
        self.dealt = nn.Parameter(torch.randn(CARDS, HOLDERS, hidden) * 0.02)
        self.read = nn.Parameter(torch.zeros(CARDS, HOLDERS, hidden))
        self.token_read = nn.Linear(dim, SUITS * HOLDERS * hidden)
        self.near_read = nn.Parameter(torch.zeros(CARDS, HOLDERS, NEAR))
        self.token_near = nn.Linear(dim, HOLDERS * NEAR)
        self.card_mix = nn.Linear(dim, SUITS * mixes[0])
        self.state_mix = nn.Linear(hidden, HOLDERS * mixes[1])
        self.mix = nn.Linear(sum(mixes) + NEAR, MIXED)
        self.out = nn.Linear(MIXED, 1, bias=False)
        for layer in (self.token_read, self.token_near):
            nn.init.zeros_(layer.weight)
            nn.init.zeros_(layer.bias)
        nn.init.zeros_(self.out.weight)

    @override
    def forward(self, y: torch.Tensor, m: torch.Tensor, h: torch.Tensor, known: torch.Tensor) -> torch.Tensor:
        """Return the nats of each card's true holder (N, cards of ORDER), 0 where it is not hidden or known.

        ``y`` (N, 15, dim) and ``m`` (N, 56, 3) are the belief net's tokens and holder logits, ``h`` the holders,
        ``known`` those of the cards I passed (-1: not one).
        """
        n = len(y)
        holder, x, sure = h[:, ORDER].long(), m[:, ORDER], known[:, ORDER, None] >= 0
        hidden = holder >= 0
        hot = functional.one_hot(holder.clamp_min(0), HOLDERS).float() * hidden[..., None]
        left = to_come(hot)
        due = to_come(torch.where(sure, hot, x.softmax(-1) * hidden[..., None]))
        x += self.room * (left.clamp_min(0.5).log() - due.clamp_min(1e-3).log())

        added = (self.dealt[ORDER] * hot[..., None]).sum(2)
        state = added.cumsum(1) - added + self.start(y[:, 0])[:, None] + self.left(left / HAND)
        state = state.relu()
        read = self.token_read(y[:, 1:]).view(n, RANKS + 1, SUITS, HOLDERS, -1)
        # In ORDER, the specials from the Dragon down.
        read = torch.cat([read[:, RANKS].flip(1), read[:, :RANKS].flip(1).flatten(1, 2)], 1)
        x += ((self.read[ORDER] + read) * state[:, :, None]).sum(-1)

        around = near(hot)
        x += (around * (self.near_read[ORDER] + self.near_weights(y))).sum(-1)

        # This layer counts the special cards in the order of the deal.
        card = self.card_mix(y[:, 1:]).view(n, RANKS + 1, SUITS, -1).flip(1).flatten(1, 2)
        card = card[:, :, None].expand(-1, -1, HOLDERS, -1)
        mixed = self.mix(torch.cat([card, self.state_mix(state).view(n, CARDS, HOLDERS, -1), around], -1))
        x += self.out(mixed.relu())[..., 0]

        logp = x.masked_fill(left <= to_come(hot * sure), -1e9).log_softmax(-1)
        return torch.where(hidden & ~sure[..., 0], -logp.gather(-1, holder.clamp_min(0)[..., None])[..., 0], 0.0)

    def near_weights(self, y: torch.Tensor) -> torch.Tensor:
        """Return what each card's token adds to ``near_read``, in the order of the deal."""
        weigh = cast("torch.Tensor", self.token_near(y[:, 1:]))
        return weigh.view(len(y), RANKS + 1, HOLDERS, NEAR).flip(1).repeat_interleave(SUITS, 1)

    def tensors(self) -> dict[str, torch.Tensor]:
        """Return what Dart ``HandHead`` reads: the products of weights that no decision changes, multiplied out."""
        room = self.left.weight.T / HAND
        card, state, around = self.mix.weight.split([*self.mixes, NEAR], 1)
        cards = self.card_mix.weight.view(SUITS, self.mixes[0], -1)
        states = self.state_mix.weight.view(HOLDERS, self.mixes[1], -1)
        return {
            "room": self.room,
            "start.weight": self.start.weight,
            "start.bias": self.start.bias,
            "start_room": room,
            "dealt": self.dealt - room,  # a dealt card also takes a place
            "read": self.read,
            "token_read.weight": self.token_read.weight,
            "token_read.bias": self.token_read.bias,
            "near_read": self.near_read,
            "token_near.weight": self.token_near.weight,
            "token_near.bias": self.token_near.bias,
            "mix_card.weight": (card @ cards).flatten(0, 1),
            "mix_card.bias": (self.card_mix.bias.view(SUITS, -1) @ card.T + self.mix.bias).flatten(),
            "mix_state.weight": (state @ states).flatten(0, 1),
            "mix_state.bias": (self.state_mix.bias.view(HOLDERS, -1) @ state.T).flatten(),
            "mix_near": around.T,
            "out": self.out.weight[0],
        }


def load_head(path: Path) -> HandHead:
    """Load the head in the belief net's file ``path``, to train it further.

    The file holds the small layer's weights multiplied out: the small layer's part for the card and the state
    becomes the identity, and they give its inputs directly.
    """
    old = {k.removeprefix(HANDS): v.float() for k, v in load_file(str(path)).items() if k.startswith(HANDS)}
    hidden, dim = old["start.weight"].shape
    head = HandHead(dim, hidden, (MIXED, MIXED))
    one = torch.eye(MIXED)
    state = {
        **{k: old[k] for k in head.state_dict() if k in old},
        "left.weight": old["start_room"].T * HAND,
        "dealt": old["dealt"] + old["start_room"],
        "card_mix.weight": old["mix_card.weight"],
        "card_mix.bias": old["mix_card.bias"],
        "state_mix.weight": old["mix_state.weight"],
        "state_mix.bias": old["mix_state.bias"],
        "mix.weight": torch.cat([one, one, old["mix_near"].T], 1),
        "mix.bias": torch.zeros(MIXED),
        "out.weight": old["out"][None],
    }
    head.load_state_dict(state)
    return head


def add_hands(belief: Path, head: HandHead, output: Path) -> None:
    """Write the net in ``belief`` with ``head`` (in place of its own, if any) to ``output``, in float16."""
    with safe_open(str(belief), framework="pt", device="cpu") as reader:
        meta = {**reader.metadata(), "hands_hidden": str(head.start.out_features)}
    net = {k: v for k, v in load_file(str(belief)).items() if not k.startswith(HANDS)}
    hands = {HANDS + k: v.detach().half().cpu().contiguous() for k, v in head.tensors().items()}
    output.parent.mkdir(parents=True, exist_ok=True)
    save_file(net | hands, str(output), metadata=meta)


def token_rows(path: Path, net: BeliefTransformer, cache: Path) -> Path:
    """Return the file in ``cache`` for the rows in ``path``: tokens ``y``, logits ``m``, holders ``h``, known ``k``."""
    out = cache / path.name
    if out.exists():
        return out
    data = np.load(path)
    ys, ms = [], []
    with torch.inference_mode(), torch.autocast("cpu", torch.bfloat16):
        for i in np.array_split(np.arange(len(data["h"])), max(1, len(data["h"]) // EVAL_CHUNK)):
            s, t, q = (torch.from_numpy(data[k][i]) for k in "stq")
            y = net.tokens(s.float(), t, q)
            ys.append(y.half())
            ms.append(net.logits(y)[:, : CARDS * HOLDERS].view(-1, CARDS, HOLDERS).half())
    cache.mkdir(parents=True, exist_ok=True)
    part = out.with_suffix(".part.npz")
    known = known_holders(torch.from_numpy(data["t"]))
    np.savez(
        part,
        y=torch.cat(ys).numpy(),
        m=torch.cat(ms).numpy(),
        h=data["h"],
        k=known,
    )
    return part.rename(out)


def load_tokens(files: list[Path]) -> Rows:
    """Load the files of :func:`token_rows`."""
    return {k: torch.cat([torch.from_numpy(np.load(f)[k]) for f in files]) for k in "ymhk"}


def hidden_cards(h: torch.Tensor, known: torch.Tensor) -> torch.Tensor:
    """Return how many cards the head deals: hidden and not known."""
    return ((h >= 0) & (known < 0)).sum()


def held_out(head: HandHead, rows: Rows) -> float:
    """Return the nats per hidden card of ``rows``."""
    with torch.inference_mode():
        parts = [
            head(rows["y"][i].float(), rows["m"][i].float(), rows["h"][i], rows["k"][i]).sum()
            for i in torch.arange(len(rows["h"])).split(EVAL_CHUNK)
        ]
    return float(torch.stack(parts).sum() / hidden_cards(rows["h"], rows["k"]))


def main() -> None:
    """Train the head and write it into the belief net's file."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--data", required=True, help="rows of value_data --moves (glob)")
    p.add_argument("--tokens", type=Path, required=True)
    p.add_argument("--belief", type=Path, required=True, help="the trained belief transformer")
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--init", type=Path, help="go on from the head in this belief net's file")
    p.add_argument("--hidden", type=int, default=32, help="of a new head")
    p.add_argument("--epochs", type=int, default=3)
    p.add_argument("--lr", type=float, default=3e-3)
    p.add_argument("--val-files", type=int, default=3)
    args = p.parse_args()
    net = load_belief(args.belief)
    if not isinstance(net, BeliefTransformer):
        p.error("--belief must be a transformer")
    files = [token_rows(f, net, args.tokens) for f in sorted(Path(args.data).parent.glob(Path(args.data).name))]
    va, tr = load_tokens(files[: args.val_files]), load_tokens(files[args.val_files :])
    head = load_head(args.init) if args.init else HandHead(tr["y"].shape[-1], args.hidden)
    name = str(args.init or "room rule alone")
    print(f"{len(tr['h'])} positions; {name} {held_out(head, va):.4f} nats per card", flush=True)
    start = time.time()

    def loss(i: torch.Tensor) -> torch.Tensor:
        h, k = tr["h"][i], tr["k"][i]
        return cast("torch.Tensor", head(tr["y"][i].float(), tr["m"][i].float(), h, k)).sum() / hidden_cards(h, k)

    def evaluate(model: HandHead, epoch: int) -> float:
        nats = held_out(model, va)
        print(f"  epoch {epoch + 1}: {nats:.4f} nats per card [{time.time() - start:.0f}s]", flush=True)
        return nats

    fit(
        head,
        torch.arange(len(tr["h"])),
        Schedule(epochs=args.epochs, batch=BATCH, lr=args.lr, weight_decay=1e-4, pct_start=0.05),
        Objective(loss=loss, evaluate=evaluate, on_best=lambda model: add_hands(args.belief, model, args.output)),
    )


if __name__ == "__main__":
    main()
