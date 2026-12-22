"""Self-check of ``schupf_calls/schupf_value.py``: ``python -m rl.tests.test_schupf_value``."""

from __future__ import annotations

from pathlib import Path

import torch

from rl.common.qnet import load_mlp
from rl.schupf_calls.schupf_net_train import DECK, SLOTS
from rl.schupf_calls.schupf_value import SEATS, SchupfValue, exchange, load_critic, rows
from rl.value import value_inputs as vi

ASSETS = Path("assets/bots")
DEALS = 6
COUNT = 4
CLOSE = 0.01


def main() -> None:
    """Exchange, the team's sign and the rows."""
    torch.manual_seed(0)
    dealt = torch.arange(DECK).view(1, SEATS, -1)
    hands = torch.zeros(1, SEATS, DECK).scatter_(2, dealt, 1.0)
    after = exchange(hands, dealt[:, :, :SLOTS])
    assert torch.equal(after.sum(1), torch.ones(1, DECK))
    # Seat 0 gives its first card to the left (seat 1), then to the partner and to the right.
    assert [int(after[0, seat, int(dealt[0, 0, slot])]) for slot, seat in enumerate((1, 2, 3))] == [1, 1, 1]

    value = SchupfValue(*load_critic(ASSETS / "tichu_value_v1.safetensors"))
    cards = torch.rand(DEALS, DECK).argsort(1).view(DEALS, SEATS, -1)
    hands = torch.zeros(DEALS, SEATS, DECK).scatter_(2, cards, 1.0)
    calls = torch.zeros(DEALS, SEATS, dtype=torch.long)
    calls[0, 1] = 2
    ours = value.worth(hands, calls).total(1.0)
    theirs = value.worth(hands.roll(-1, 1), calls.roll(-1, 1)).total(1.0)
    assert torch.allclose(ours, -theirs, atol=CLOSE)
    # Every high card in one hand is worth a lot to its team.
    strong = [vi.DRAGON, vi.PHOENIX, 12, 25, 38, 51, 11, 24, 37, 50, 10, 23, 36, 49]
    rest = [c for c in range(DECK) if c not in strong]
    best = torch.zeros(1, SEATS, DECK).scatter_(2, torch.tensor(strong + rest).view(1, SEATS, -1), 1.0)
    assert float(value.worth(best, calls[1:2]).points) > 0

    r = rows(load_mlp(ASSETS / "tichu_schupf_net.safetensors").eval(), value, DEALS, COUNT, 1.5)
    assert r["passes"].shape == (DEALS * SEATS, COUNT, SLOTS)
    assert r["points"].shape == (DEALS * SEATS, COUNT)
    ordered = r["passes"].sort(2).values
    assert bool((ordered[:, :, 1:] != ordered[:, :, :-1]).all())
    # The same pass has the same worth.
    same = (r["passes"] == r["passes"][:, :1]).all(2)
    assert torch.allclose(r["points"][same], r["points"][:, :1].expand(-1, COUNT)[same], atol=CLOSE)


if __name__ == "__main__":
    main()
