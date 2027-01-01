#!/usr/bin/env python3
"""Check the PPO trainer: rows, lambda-returns, the critic's call bonuses, both actors (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_ppo
"""

from __future__ import annotations

import copy
import json
import math
import tempfile
from pathlib import Path
from typing import TYPE_CHECKING

import numpy as np
import torch

from rl.common.qnet import QNetwork, linear_layers
from rl.ppo.call_actor import CallActor, call_inputs, call_log_probs, load_call_actor, save_call_actor
from rl.ppo.critic import first_out, round_value
from rl.ppo.deep_net import DeepPlayNet, DeepShape, load_deep_net, save_deep_net
from rl.ppo.distill import agreement, losses
from rl.ppo.holders import holder_head, holder_loss
from rl.ppo.magnet import kl_to, mix_uniform
from rl.ppo.match_value import WIN, lookup, match_value, round_results, totals_before, win_table
from rl.ppo.ppo_data import CALL, CALL_FEATURE_COUNT, CARDS, GRAND, PLAY, ROUND_INPUT_COUNT, SCHUPF, VERSION, load
from rl.ppo.ppo_train import Learner, PpoConfig, call_decisions, lambda_returns, log_probs, update
from rl.ppo.schupf_actor import schupf_inputs, schupf_log_probs
from rl.ppo.widen import widen
from rl.schema import ACTION_FEATURE_COUNT, ACTION_OFFSET, TOTAL_FEATURE_COUNT
from rl.value.value_train import CLASSES
from rl.value.value_transformer import CardTransformer, Layout

if TYPE_CHECKING:
    from collections.abc import Sequence

# A row's header ints: action count, chosen index, match, round, seat, decision number, our points, theirs and
# the card difference.
Row = tuple[int, int, int, int, int, int, int, int, int]
Item = Row | tuple[Row, float] | tuple[Row, float, int]


def _write(path: Path, rows: Sequence[Item]) -> None:
    """Write rows as ppo_rows does: no calls, nobody out.

    The state is filled with the row's index, and ``index % 3`` round inputs (0, 1, ..) are on.

    A ``(row, margin)`` is a Tichu call decision (``row``'s action count 2, chosen 1 = called) with that margin;
    ``(row, margin, kind)`` a call of that kind (CALL or GRAND) or a SCHUPF of a hand with every card.
    """
    with path.open("wb") as fh:
        head = {"s": ACTION_OFFSET, "a": ACTION_FEATURE_COUNT, "c": CALL_FEATURE_COUNT}
        head |= {"h": ROUND_INPUT_COUNT, "version": VERSION}
        fh.write(json.dumps(head).encode() + b"\n")
        for i, item in enumerate(rows):
            row, margin, kind = _parts(item)
            fh.write(np.asarray([kind, *row, i % 3], "<i4").tobytes())
            fh.write(np.asarray([0, 2, 3, -1, 0, 0, 0, 0], "<i1").tobytes())
            fh.write(np.full(CARDS, -1, "<i1").tobytes())
            if margin is None:
                fh.write(np.full(ACTION_OFFSET, i, "<f4").tobytes())
                fh.write(np.zeros(row[0] * ACTION_FEATURE_COUNT, "<f4").tobytes())
            else:
                fh.write(np.full(CALL_FEATURE_COUNT, i, "<f4").tobytes())
                fh.write(np.asarray([margin], "<f4").tobytes())
            fh.write(np.arange(i % 3, dtype="<i4").tobytes())


def _parts(item: Item) -> tuple[Row, float | None, int]:
    """Return a row item's header ints, margin (None: a play) and kind."""
    if not isinstance(item[0], tuple):
        return item, None, PLAY
    if len(item) == 3:
        return item
    row, margin = item
    return row, margin, CALL


def test_rows_join_files() -> None:
    """Two files: starts run on, each file's matches are its own, z keeps the call bonuses, v does not."""
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(2, 1, 5, 0, 0, 0, 225, -25, 50), (3, 0, 5, 0, 1, 0, -25, 225, -50)])
        _write(Path(d, "b.bin"), [(4, 3, 5, 0, 2, 0, 100, 0, 100)])
        rows = load(sorted(Path(d).glob("*.bin")))
    assert rows.starts.tolist() == [0, 2, 5, 9]
    assert rows.chosen.tolist() == [1, 0, 3]
    assert rows.match.tolist() == [0, 0, 1]
    assert rows.z.tolist() == [250.0, -250.0, 100.0]
    assert rows.v.tolist() == [50.0, -50.0, 100.0]
    assert rows.s[:, 0].tolist() == [0.0, 1.0, 0.0]
    assert rows.last.tolist() == [3, 3, 3]
    assert rows.on_starts.tolist() == [0, 0, 1, 1]
    assert rows.on.tolist() == [0]
    assert rows.first_now.tolist() == [-1, -1, -1]


def test_lambda_returns_follow_each_seat_to_the_result() -> None:
    """Per seat and round, G = (1 - lam) V' + lam G' backwards from the result; seats do not mix."""
    with tempfile.TemporaryDirectory() as d:
        _write(
            Path(d, "a.bin"),
            [
                (2, 0, 0, 0, 0, 0, 100, 0, 0),
                (2, 0, 0, 0, 1, 0, 0, 100, 0),
                (2, 0, 0, 0, 0, 1, 100, 0, 0),
                (2, 0, 0, 0, 0, 2, 100, 0, 0),
            ],
        )
        rows = load([Path(d, "a.bin")])
    v = torch.tensor([10.0, 20.0, 30.0, 40.0])
    g = lambda_returns(rows, v, 0.5)
    last = 100.0
    mid = 0.5 * 40 + 0.5 * last
    assert torch.allclose(g, torch.tensor([0.5 * 30 + 0.5 * mid, -100.0, mid, last]))


def test_round_value_adds_the_calls() -> None:
    """A sure first out by self with a Tichu: +100; by left with a Grand: -200 more; nobody calls: the diff."""
    out = torch.full((1, 2 * CLASSES), -30.0)
    out[0, 2 + 4 * 0 + 1] = 30.0  # self first, left last
    out[0, CLASSES + 2 + 1] = 0.4  # card difference 40 at scale 100
    none = torch.zeros(1, 4, dtype=torch.long)
    nobody = torch.full((1,), -1)
    assert torch.allclose(round_value(out, 100.0, none, nobody), torch.tensor([40.0]), atol=1e-3)
    tichu = torch.tensor([[1, 2, 0, 0]])
    assert torch.allclose(round_value(out, 100.0, tichu, nobody), torch.tensor([40.0 + 100 + 200]), atol=1e-3)
    # Left is already out first: own Tichu fails, left's Grand is made.
    assert torch.allclose(round_value(out, 100.0, tichu, torch.tensor([1])), torch.tensor([40.0 - 100 - 200]))


def test_win_table_knows_the_score() -> None:
    """Equal totals are even, a lead helps, the sides mirror each other, 1000 points win."""
    table = win_table(torch.tensor([[100.0, 0.0], [60.0, 40.0], [200.0, 0.0]]))

    def at(ours: float, theirs: float) -> float:
        return float(lookup(table, torch.tensor([ours]), torch.tensor([theirs])))

    assert abs(at(300, 300) - 0.5) < 1e-4
    assert abs(at(700, 400) + at(400, 700) - 1) < 1e-4
    assert 0.5 < at(500, 400) < at(900, 400) < 1
    assert at(1000, 900) == 1
    assert at(900, 1100) == 0


def test_match_totals_add_up_the_rounds() -> None:
    """The totals before a round are the earlier rounds', from the seat's side; each round counts once."""
    with tempfile.TemporaryDirectory() as d:
        _write(
            Path(d, "a.bin"),
            [
                (2, 0, 0, 0, 0, 0, 170, 30, 40),
                (2, 0, 0, 0, 1, 0, 30, 170, -40),
                (2, 0, 0, 1, 1, 0, 200, 0, 200),
                (2, 0, 0, 2, 2, 0, 50, 50, 0),
            ],
        )
        rows = load([Path(d, "a.bin")])
    ours, theirs = totals_before(rows)
    assert ours.tolist() == [0, 0, 30, 170]
    assert theirs.tolist() == [0, 0, 170, 230]
    assert round_results(rows).tolist() == [[170, 30], [0, 200], [50, 50]]


def test_match_value_is_the_win_chance_after_the_round() -> None:
    """A sure first out with a Tichu at 850 wins the match; without the call it may not."""
    table = win_table(torch.tensor([[100.0, 0.0], [60.0, 40.0]]))
    out = torch.full((1, 2 * CLASSES), -30.0)
    out[0, 2 + 4 * 0 + 1] = 30.0  # self first, left last
    out[0, CLASSES + 2 + 1] = 0.2  # 60 to 40 at scale 100
    nobody, ours, theirs = torch.full((1,), -1), torch.tensor([850.0]), torch.tensor([900.0])
    tichu = match_value(table, out, 100.0, (torch.tensor([[1, 0, 0, 0]]), nobody, ours, theirs))
    none = match_value(table, out, 100.0, (torch.zeros(1, 4, dtype=torch.long), nobody, ours, theirs))
    assert torch.allclose(tichu, torch.tensor([WIN]), atol=0.1)
    assert torch.allclose(none, WIN * lookup(table, torch.tensor([910.0]), torch.tensor([940.0])), atol=0.1)


def test_widened_net_plays_the_same_and_its_new_units_learn() -> None:
    """The outputs stay; the new units' output weights get a gradient."""
    torch.manual_seed(3)
    net = QNetwork(TOTAL_FEATURE_COUNT, [8, 6, 4])
    wide = widen(net, [32, 16, 8])
    x = torch.rand(5, TOTAL_FEATURE_COUNT)
    assert torch.allclose(wide(x), net(x), atol=1e-6)
    wide(x).sum().backward()
    grad = linear_layers(wide)[-1].weight.grad
    assert grad is not None
    assert float(grad[0, 4:].abs().sum()) > 0


def test_holder_task_learns_who_holds_a_card() -> None:
    """One unseen card, always with the partner: the loss of the task falls towards zero."""
    torch.manual_seed(4)
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(2, i % 2, i, 0, 0, 0, 50, 50, 0) for i in range(8)])
        rows = load([Path(d, "a.bin")])
    rows.h[:, 7] = 1
    actor = QNetwork(TOTAL_FEATURE_COUNT, [8, 8])
    head = holder_head(actor)
    opt = torch.optim.Adam([*actor.parameters(), *head.parameters()], lr=1e-2)
    for _ in range(100):
        opt.zero_grad()
        loss = holder_loss(actor, head, rows, rows.plays)
        loss.backward()
        opt.step()
    assert float(loss.detach()) < 0.1


def test_first_out_splits_double_victories() -> None:
    """A double victory of ours goes to self and partner in proportion to their other first outs."""
    p = torch.zeros(1, CLASSES)
    p[0, 0] = 0.5
    p[0, 2 + 4 * 0 + 1] = 0.3  # self first
    p[0, 2 + 4 * 2 + 1] = 0.1  # partner first
    p[0, 2 + 4 * 1 + 2] = 0.1  # left first
    first = first_out(p)
    assert torch.allclose(first, torch.tensor([[0.3 + 0.375, 0.1, 0.1 + 0.125, 0.0]]))


def test_log_probs_are_a_softmax_of_points_over_temperature() -> None:
    """A net that scores every action alike: log p = -log(actions), entropy = log(actions)."""
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(2, 1, 0, 0, 0, 0, 0, 0, 0), (4, 2, 0, 0, 1, 0, 0, 0, 0)])
        rows = load([Path(d, "a.bin")])
    net = QNetwork(TOTAL_FEATURE_COUNT, [8])
    with torch.no_grad():
        for p in net.parameters():
            p.zero_()
    logp, entropy = log_probs(net, rows, torch.arange(2), 10.0)
    expected = torch.log(torch.tensor([2.0, 4.0]))
    assert torch.allclose(logp, -expected)
    assert torch.allclose(entropy, expected)


def test_update_moves_toward_the_better_action() -> None:
    """Decisions whose drawn action won get more probability after an update."""
    torch.manual_seed(0)
    rows_list: list[Row] = []
    for m in range(64):
        win = m % 2 == 0
        rows_list.append((2, 0 if win else 1, m, 0, 0, 0, 100 if win else 0, 0 if win else 100, 0))
    with tempfile.TemporaryDirectory() as d:
        path = Path(d, "a.bin")
        _write(path, rows_list)
        rows = load([path])
    # Action features: the first action has a 1 in column 0, the second not.
    rows.a[0::2, 0] = 1.0
    actor = QNetwork(TOTAL_FEATURE_COUNT, [8])
    critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=1e-2),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
        scale=100.0,
    )
    first = torch.zeros(rows.decisions, dtype=torch.long)
    with torch.no_grad():
        before = float(log_probs(actor, rows, torch.arange(rows.decisions), 10.0)[0][rows.chosen == first].mean())
    cfg = PpoConfig(epochs=4, batch=16, target_kl=10.0)
    for _ in range(3):
        update(learner, rows, cfg)
    with torch.no_grad():
        after = float(log_probs(actor, rows, torch.arange(rows.decisions), 10.0)[0][rows.chosen == first].mean())
    assert after > before


def test_a_gradient_that_is_not_finite_stops_the_update() -> None:
    """The update raises before the step that would turn every weight into NaN."""
    with tempfile.TemporaryDirectory() as d:
        path = Path(d, "a.bin")
        _write(path, [(2, 0, m, 0, 0, 0, 100, 0, 0) for m in range(4)])
        rows = load([path])
    actor = QNetwork(TOTAL_FEATURE_COUNT, [8])
    critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=1e-2),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
        scale=float("inf"),
    )
    stopped = ""
    try:
        update(learner, rows, PpoConfig(epochs=1, batch=4))
    except RuntimeError as e:
        stopped = str(e)
    assert "non-finite" in stopped
    assert all(bool(torch.isfinite(p).all()) for p in actor.parameters())


def test_call_rows_have_no_actions() -> None:
    """A call between two plays: the plays' actions run on, the call's features and margin are kept."""
    with tempfile.TemporaryDirectory() as d:
        _write(
            Path(d, "a.bin"),
            [(2, 1, 0, 0, 0, 0, 0, 0, 0), ((2, 1, 0, 0, 0, 1, 0, 0, 0), 0.25), (3, 2, 0, 0, 0, 2, 0, 0, 0)],
        )
        rows = load([Path(d, "a.bin")])
    assert rows.kind.tolist() == [PLAY, CALL, PLAY]
    assert rows.starts.tolist() == [0, 2, 2, 5]
    assert rows.plays.tolist() == [0, 2]
    assert rows.call_rows.tolist() == [1]
    assert rows.margin.tolist() == [0.25]
    assert rows.s[1, :1].tolist() == [1.0]
    assert rows.received.shape == (1, CALL_FEATURE_COUNT - ACTION_OFFSET)


def test_fresh_call_actor_is_the_heuristic() -> None:
    """A fresh actor's logit is the margin times its weight; it survives a save and load."""
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [((2, 1, 0, 0, 0, 0, 0, 0, 0), 0.2), ((2, 0, 0, 0, 1, 0, 0, 0, 0), -0.3)])
        rows = load([Path(d, "a.bin")])
        actor = CallActor.fresh(10.0)
        logp, _ = call_log_probs(actor, rows, torch.arange(2))
        expected = torch.nn.functional.logsigmoid(torch.tensor([2.0, 3.0]))
        assert torch.allclose(logp, expected)
        save_call_actor(actor, Path(d, "c.safetensors"))
        again = load_call_actor(Path(d, "c.safetensors"))
    assert abs(float(again.margin_weight.detach()) - 10.0) < 1e-6
    with torch.no_grad():
        assert torch.allclose(call_log_probs(again, rows, torch.arange(2))[0], expected)


def test_update_learns_calls_that_pay() -> None:
    """Calls at margin 0 that win and passes at margin 0 that lose: the call probability there goes up."""
    torch.manual_seed(0)
    items: list[Item] = []
    for m in range(64):
        us, them = (200, 0) if m % 2 == 0 else (0, 100)
        items += [((2, int(us > 0), m, 0, 0, 0, us, them, 0), 0.0), (2, 0, m, 0, 0, 1, us, them, 0)]
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), items)
        rows = load([Path(d, "a.bin")])
    actor = QNetwork(TOTAL_FEATURE_COUNT, [8])
    call = CallActor.fresh()
    critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=1e-3),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
        scale=100.0,
        call_actor=call,
        call_opt=torch.optim.Adam(call.parameters(), lr=1e-2),
    )
    cfg = PpoConfig(epochs=0, call_epochs=4, call_batch=16, target_kl=10.0)
    for _ in range(3):
        stats = update(learner, rows, cfg)
    assert abs(stats.call_rate - 0.5) < 1e-9
    with torch.no_grad():
        p = torch.sigmoid(call(*call_inputs(rows, torch.arange(rows.call_rows.numel()))))
    assert float(p.mean()) > 0.6


def test_a_calls_return_reads_its_own_seats_next_decisions() -> None:
    """A call and the three decisions of its seat after it, not a fourth, another seat's or the next round's."""
    items: list[Item] = [((2, 1, 0, 0, 0, 0, 100, 0, 100), 0.0)]
    items += [(2, 0, 0, 0, 0, n, 100, 0, 100) for n in range(1, 5)]
    items += [(2, 0, 0, 0, 1, 1, 100, 0, 100), (2, 0, 0, 1, 0, 0, 100, 0, 100)]
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), items)
        assert sorted(call_decisions(load([Path(d, "a.bin")])).tolist()) == [0, 1, 2, 3]


def test_grand_actor_learns_its_own_calls() -> None:
    """Grand calls at margin 0 that win: the Grand actor calls more there; the Tichu actor, with no rows, stays."""
    torch.manual_seed(0)
    items: list[Item] = []
    for m in range(64):
        us, them = (300, 0) if m % 2 == 0 else (0, 100)
        items += [((2, int(us > 0), m, 0, 0, 0, us, them, 0), 0.0, GRAND), (2, 0, m, 0, 0, 1, us, them, 0)]
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), items)
        rows = load([Path(d, "a.bin")])
    assert rows.calls_of(GRAND).numel() == 64
    assert rows.calls_of(CALL).numel() == 0
    actor = QNetwork(TOTAL_FEATURE_COUNT, [8])
    call, grand = CallActor.fresh(), CallActor.fresh()
    before = [p.detach().clone() for p in call.parameters()]
    critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=1e-3),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
        scale=100.0,
        call_actor=call,
        call_opt=torch.optim.Adam(call.parameters(), lr=1e-2),
        grand_actor=grand,
        grand_opt=torch.optim.Adam(grand.parameters(), lr=1e-2),
    )
    cfg = PpoConfig(epochs=0, call_epochs=4, call_batch=16, target_kl=10.0)
    for _ in range(3):
        stats = update(learner, rows, cfg)
    assert abs(stats.grand_rate - 0.5) < 1e-9
    assert stats.call_epochs == 0
    assert all(map(torch.equal, before, call.parameters(), strict=True))
    with torch.no_grad():
        p = torch.sigmoid(grand(*call_inputs(rows, rows.calls_of(GRAND))))
    assert float(p.mean()) > 0.6


def test_schupf_actor_learns_the_passes_that_pay() -> None:
    """Three different cards are drawn; the pass that wins becomes likelier than the one that loses."""
    torch.manual_seed(0)
    wins, loses = (((a * CARDS) + b) * CARDS + c for a, b, c in ((3, 4, 5), (6, 7, 8)))
    items: list[Item] = [
        ((1, wins if m % 2 else loses, m, 0, 0, 0, 100 * (m % 2), 100 - 100 * (m % 2), 0), 0.0, SCHUPF)
        for m in range(64)
    ]
    items.append((2, 0, 64, 0, 0, 0, 0, 100, 0))
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), items)
        rows = load([Path(d, "a.bin")])
    net = QNetwork(schupf_inputs(rows, torch.arange(1)).shape[1], [8], 3 * CARDS)
    with torch.no_grad():
        flat = QNetwork(schupf_inputs(rows, torch.arange(1)).shape[1], [], 3 * CARDS)
        for p in flat.parameters():
            p.zero_()
        expected = -math.log(56 * 55 * 54)
        assert abs(float(schupf_log_probs(flat, rows, torch.arange(1))[0]) - expected) < 1e-4
    actor = QNetwork(TOTAL_FEATURE_COUNT, [8])
    critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
    learner = Learner(
        actor=actor,
        actor_opt=torch.optim.Adam(actor.parameters(), lr=1e-3),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
        scale=100.0,
        schupf_actor=net,
        schupf_opt=torch.optim.Adam(net.parameters(), lr=1e-2),
    )
    before = schupf_log_probs(net, rows, torch.arange(2))[0].detach()
    stats = update(learner, rows, PpoConfig(epochs=0, call_epochs=4, call_batch=16, target_kl=10.0))
    after = schupf_log_probs(net, rows, torch.arange(2))[0].detach()
    assert stats.schupf_epochs > 0
    assert float((after - before) @ torch.tensor([-1.0, 1.0])) > 0


def test_distill_loss_is_zero_for_the_teacher_itself() -> None:
    """KL(teacher || student) is 0 when the student is the teacher, positive for another net."""
    torch.manual_seed(0)
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(3, 0, 0, 0, 0, 0, 0, 0, 0), (2, 1, 0, 0, 1, 0, 0, 0, 0)])
        rows = load([Path(d, "a.bin")])
    rows.a.normal_()
    teacher, other = QNetwork(TOTAL_FEATURE_COUNT, [8]), QNetwork(TOTAL_FEATURE_COUNT, [8])
    with torch.no_grad():
        assert abs(float(losses(teacher, teacher, rows, rows.plays, 5.0)[0])) < 1e-6
        assert float(losses(other, teacher, rows, rows.plays, 5.0)[0]) > 0
        assert agreement(teacher, teacher, rows, 5.0)["same_best"] == 1


def test_deep_net_learns_survives_a_file_and_follows_the_reward() -> None:
    """A deep student approaches its teacher, plays the same after saving, and a PPO update moves it."""
    torch.manual_seed(0)
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(3, i % 3, i, 0, 0, 0, 100 * (i % 3), 0, 0) for i in range(48)])
        rows = load([Path(d, "a.bin")])
        rows.a.normal_()
        rows.s.normal_()
        teacher, net = QNetwork(TOTAL_FEATURE_COUNT, [8]), DeepPlayNet(DeepShape(32, 16, 2, (16,)))
        opt = torch.optim.Adam(net.parameters(), lr=3e-3)
        first = float(losses(net, teacher, rows, rows.plays, 50.0)[0].detach())
        for _ in range(200):
            opt.zero_grad()
            kl, _, tasks = losses(net, teacher, rows, rows.plays, 50.0)
            (kl + 0.1 * tasks).backward()
            opt.step()
        assert float(losses(net, teacher, rows, rows.plays, 50.0)[0].detach()) < 0.2 * first
        save_deep_net(net, Path(d, "net.safetensors"))
        again = load_deep_net(Path(d, "net.safetensors"))
    with torch.no_grad():
        assert torch.allclose(again(rows, rows.plays), net(rows, rows.plays), atol=1e-5)
    critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
    learner = Learner(
        actor=net,
        actor_opt=torch.optim.Adam(net.parameters(), lr=1e-3),
        critic=critic,
        critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
        scale=100.0,
    )
    good = rows.chosen == 2
    with torch.no_grad():
        before = log_probs(net, rows, rows.plays, 5.0)[0]
    stats = update(learner, rows, PpoConfig(epochs=4, batch=16, target_kl=10.0, temperature=5.0, holders=0.1))
    with torch.no_grad():
        after = log_probs(net, rows, rows.plays, 5.0)[0]
    assert stats.holder_nll >= 0
    assert float((after - before)[good].mean()) > 0


def test_a_deep_net_starts_from_its_base() -> None:
    """With a base it first plays exactly as the base, also after a file, and learns from there."""
    torch.manual_seed(0)
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), [(3, i % 3, i, 0, 0, 0, 0, 0, 0) for i in range(6)])
        rows = load([Path(d, "a.bin")])
        rows.a.normal_()
        base, net = QNetwork(TOTAL_FEATURE_COUNT, [8]), DeepPlayNet(DeepShape(16, 16, 1, (16,)))
        net.start_from(base)
        save_deep_net(net, Path(d, "net.safetensors"))
        again = load_deep_net(Path(d, "net.safetensors"))
    assert abs(float(losses(again, base, rows, rows.plays, 5.0)[0].detach())) < 1e-6
    losses(again, base, rows, rows.plays, 5.0)[1].backward()
    grad = linear_layers(again.head)[-1].weight.grad
    assert grad is not None
    assert float(grad.abs().sum()) > 0


def test_magnet_keeps_every_move_alive() -> None:
    """Mixed with uniform play the magnet is a distribution; the KL is 0 to itself and falls towards its moves."""
    group = torch.tensor([0, 0, 1, 1, 1])
    logp = torch.log(torch.tensor([0.999999, 0.000001, 0.5, 0.25, 0.25]))
    magnet = mix_uniform(logp, group, 2, 0.2)
    sums = torch.zeros(2).scatter_add(0, group, magnet.exp())
    assert torch.allclose(sums, torch.ones(2))
    assert float(magnet[1].exp()) > 0.09
    assert torch.allclose(kl_to(logp, logp, group, 2), torch.zeros(2))
    assert bool((kl_to(logp, magnet, group, 2) > 0).all())


def test_magnet_holds_the_actor() -> None:
    """With a strong pull the actor stays closer to the magnet than without."""
    rows_list: list[Row] = [
        (2, m % 2, m, 0, 0, 0, 100 if m % 2 == 0 else 0, 0 if m % 2 == 0 else 100, 0) for m in range(64)
    ]
    with tempfile.TemporaryDirectory() as d:
        _write(Path(d, "a.bin"), rows_list)
        rows = load([Path(d, "a.bin")])
    rows.a[0::2, 0] = 1.0

    def distance(weight: float) -> float:
        torch.manual_seed(0)
        actor = QNetwork(TOTAL_FEATURE_COUNT, [8])
        critic = CardTransformer(2 * CLASSES, Layout(hands_only=True, context=True, rank_tokens=True), 8, 1, 2)
        magnet = copy.deepcopy(actor)
        learner = Learner(
            actor=actor,
            actor_opt=torch.optim.Adam(actor.parameters(), lr=1e-2),
            critic=critic,
            critic_opt=torch.optim.Adam(critic.parameters(), lr=1e-3),
            scale=100.0,
            magnet=magnet,
        )
        cfg = PpoConfig(epochs=4, batch=16, target_kl=10.0, entropy=0.0, magnet=weight, magnet_uniform=0.0)
        for _ in range(3):
            update(learner, rows, cfg)
        with torch.no_grad():
            return float(losses(magnet, actor, rows, rows.plays, 10.0)[0])

    assert distance(10.0) < 0.5 * distance(0.0)


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print(f"ok {name}")
