"""The chance of winning the match, as PPO's reward instead of the round's points (``ppo_loop --reward=match``).

:func:`win_table` gives P(win) for every pair of totals before a round, by value iteration over the round results
of the self-play itself. A decision's reward is P(win) at the totals after its round; the critic's value is the
same P(win), expected over the round's outcome classes with the calls' bonuses.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

import torch
from torch.nn import functional

from rl.play.critic import BONUS
from rl.value.value_train import CLASSES, DOUBLE, DOUBLES

if TYPE_CHECKING:
    from rl.play.ppo_data import PpoRows

STEP = 5  # every round result is a multiple of 5 points
LOW, TARGET, HIGH = -1000, 1000, 1800
SWEEPS = 150
WIN = 1000.0  # reward units of a won match (the advantages are standardised; this is for the log)


def win_table(results: torch.Tensor) -> torch.Tensor:
    """Return P(win) at the totals (ours, theirs), from :data:`LOW` in steps of :data:`STEP`.

    ``results`` (N, 2): rounds' points of the two teams; each counts from both sides, so the teams are equal.
    """
    both = torch.cat([results, results.flip(1)]).long().cpu()
    kinds, counts = torch.unique(both, dim=0, return_counts=True)
    p = (counts / counts.sum()).tolist()
    moves = [(int(a) // STEP, int(b) // STEP) for a, b in kinds.tolist()]
    n = (HIGH - LOW) // STEP + 1
    totals = torch.arange(n) * STEP + LOW
    ours, theirs = totals[:, None], totals[None, :]
    over = (torch.maximum(ours, theirs) >= TARGET) & (ours != theirs)
    final = (ours > theirs).float()
    win = torch.where(over, final, 0.5)
    pad = max(max(abs(a), abs(b)) for a, b in moves)
    for _ in range(SWEEPS):
        wide = functional.pad(win[None, None], (pad,) * 4, mode="replicate")[0, 0]
        new = torch.zeros_like(win)
        for (a, b), q in zip(moves, p, strict=True):
            new += q * wide[pad + a : pad + a + n, pad + b : pad + b + n]
        win = torch.where(over, final, new)
    return win


def round_results(rows: PpoRows) -> torch.Tensor:
    """Return the two teams' points of every round (N, 2), each round once."""
    key = rows.match * (int(rows.round.max()) + 1) + rows.round
    of_round, slot = torch.unique(key, return_inverse=True)
    results = torch.zeros(len(of_round), 2, device=key.device)
    even = rows.seat % 2 == 0
    results[slot] = torch.stack([torch.where(even, rows.us, rows.them), torch.where(even, rows.them, rows.us)], 1)
    return results


def lookup(table: torch.Tensor, ours: torch.Tensor, theirs: torch.Tensor) -> torch.Tensor:
    """Return ``table`` at the totals ``ours`` and ``theirs``, linear between its points."""
    n = len(table)
    x = ((ours - LOW) / STEP).clamp(0, n - 1.001)
    y = ((theirs - LOW) / STEP).clamp(0, n - 1.001)
    i, j = x.long(), y.long()
    u, v = x - i, y - j
    low = table[i, j] * (1 - v) + table[i, j + 1] * v
    high = table[i + 1, j] * (1 - v) + table[i + 1, j + 1] * v
    return low * (1 - u) + high * u


def totals_before(rows: PpoRows) -> tuple[torch.Tensor, torch.Tensor]:
    """Return each decision's team's and the other team's match totals before its round."""
    shape = (int(rows.match.max()) + 1, int(rows.round.max()) + 1)
    even = rows.seat % 2 == 0
    before = []
    for points in (torch.where(even, rows.us, rows.them), torch.where(even, rows.them, rows.us)):
        of_round = torch.zeros(shape, device=points.device)
        of_round[rows.match, rows.round] = points
        before.append((of_round.cumsum(1) - of_round)[rows.match, rows.round])
    return torch.where(even, before[0], before[1]), torch.where(even, before[1], before[0])


def match_returns(table: torch.Tensor, rows: PpoRows) -> torch.Tensor:
    """Return each decision's reward: the chance of winning after its round (:data:`WIN` = certain)."""
    ours, theirs = totals_before(rows)
    return WIN * lookup(table, ours + rows.us, theirs + rows.them)


def _call_points(calls: torch.Tensor, first: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Return our and their call bonuses when the relative seat ``first`` goes out first."""
    bonus = BONUS.to(calls.device)[calls]
    made = torch.where(functional.one_hot(first, 4) == 1, bonus, -bonus)
    return made[:, 0] + made[:, 2], made[:, 1] + made[:, 3]


def match_value(
    table: torch.Tensor,
    out: torch.Tensor,
    scale: float,
    context: tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor],
) -> torch.Tensor:
    """Return the expected reward of the critic's raw outputs ``out``.

    ``context``: the calls, who is out first (-1 nobody), and our and their totals before the round.
    """
    calls, first_now, ours, theirs = context
    p = functional.softmax(out[:, :CLASSES], 1)
    cards = out[:, CLASSES : 2 * CLASSES] * scale
    first = p[:, DOUBLES:].reshape(-1, 4, 4).sum(2)
    value = torch.zeros(len(out), device=out.device)

    def add(chance: torch.Tensor, points: tuple[torch.Tensor, torch.Tensor], seat: int) -> None:
        who = torch.where(first_now >= 0, first_now, seat)
        us, them = _call_points(calls, who)
        value.add_(chance * lookup(table, ours + points[0] + us, theirs + points[1] + them))

    full, none = torch.full_like(value, DOUBLE), torch.zeros_like(value)
    for side, points in enumerate(((full, none), (none, full))):
        a, b = first[:, side], first[:, side + 2]
        share = torch.where(a + b > 0, a / (a + b).clamp_min(1e-12), 0.5)
        add(p[:, side] * share, points, side)
        add(p[:, side] * (1 - share), points, side + 2)
    for cls in range(DOUBLES, CLASSES):
        half = cards[:, cls].clamp(-150, 150) / 2
        add(p[:, cls], (50 + half, 50 - half), (cls - DOUBLES) // 4)
    return WIN * value
