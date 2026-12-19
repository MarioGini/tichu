#!/usr/bin/env python3
"""Check value_train.py's TD-lambda targets (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_value_train
"""

from __future__ import annotations

import math

import torch

from rl.value.value_train import td_lambda_targets


def _close(a: list[float], b: list[float]) -> bool:
    return len(a) == len(b) and all(math.isclose(x, y, abs_tol=1e-5) for x, y in zip(a, b, strict=True))


def test_lambda_one_is_the_result() -> None:
    """Lambda 1: every target is the actual result."""
    z = torch.tensor([30.0, -30.0, 30.0])  # one round, +30 for team 0
    v = torch.tensor([99.0, 99.0, 99.0])
    g = td_lambda_targets(z, v, torch.tensor([0, 1, 0]), torch.tensor([0, 0, 1]), 1.0)
    assert torch.equal(g, z)


def test_bootstraps_from_the_next_row_with_team_signs() -> None:
    """Each target blends the next row's value and target, negated across teams."""
    # One round: rows of team 0, team 1, team 0; result +40 for team 0.
    z = torch.tensor([40.0, -40.0, 40.0])
    v = torch.tensor([0.0, -20.0, 30.0])
    g = td_lambda_targets(z, v, torch.tensor([0, 1, 0]), torch.tensor([0, 0, 1]), 0.5)
    g2 = 40.0  # the last row: the result
    g1 = -(0.5 * 30.0 + 0.5 * g2)  # team 1 sees team 0's values negated
    g0 = -(0.5 * -20.0 + 0.5 * g1)
    assert _close(g.tolist(), [g0, g1, g2]), g


def test_rounds_do_not_mix() -> None:
    """A round's last row is never bootstrapped from the next round."""
    # Two rounds of two rows: each round's last row keeps its own result.
    z = torch.tensor([5.0, 5.0, -7.0, -7.0])
    v = torch.tensor([0.0, 100.0, 0.0, 50.0])
    g = td_lambda_targets(z, v, torch.zeros(4, dtype=torch.long), torch.tensor([0, 1, 0, 1]), 0.0)
    assert _close(g.tolist(), [100.0, 5.0, 50.0, -7.0]), g


def test_rejects_an_unfinished_round() -> None:
    """Rows that do not end on a round's last row are refused."""
    try:
        td_lambda_targets(torch.zeros(2), torch.zeros(2), torch.zeros(2), torch.tensor([1, 0]), 0.5)
    except ValueError:
        return
    msg = "expected ValueError"
    raise AssertionError(msg)


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
