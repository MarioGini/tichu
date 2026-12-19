#!/usr/bin/env python3
"""Check rollout_train.py's data loading: jsonl, npz caches, old layouts (no pytest needed).

rl/.venv/bin/python -m rl.tests.test_rollout_train
"""

from __future__ import annotations

import argparse
import json
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
import torch

from rl.common.qnet import QNetwork, carries_belief, export_safetensors, load_qnetwork_from_safetensors
from rl.data.data_upgrade import BEAT
from rl.play.rollout_train import (
    BELIEF_COUNT,
    BeliefQNetwork,
    add_belief_inputs,
    evaluate,
    export_play_net,
    load,
    play_net,
    save_npz,
)
from rl.schema import (
    ACTION_FEATURE_COUNT,
    LEGACY_ACTION_FEATURE_COUNT,
    LEGACY_STATE_PREFIX,
    STATE_FEATURE_COUNT,
    TOTAL_FEATURE_COUNT,
)


def _state(seed: int) -> list[float]:
    return [float(v) for v in np.random.default_rng(seed).random(STATE_FEATURE_COUNT).round(3)]


def _row(episode: int, state: list[float], q: list[float | None], **extra: object) -> dict[str, Any]:
    rng = np.random.default_rng(episode * 31 + len(q))
    return {
        "episode": episode,
        "state_features": state,
        "legal_play_action_features": rng.random((len(q), ACTION_FEATURE_COUNT)).round(3).tolist(),
        "legal_play_chosen_index": 0,
        "q_rollout": q,
        "q_rollout_own": [50.0] * len(q),
        **extra,
    }


def _write(path: Path, rows: list[dict[str, Any]]) -> None:
    path.write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8")


def check_synthetic() -> None:
    """Check synthetic rows through jsonl, the npz cache, recency weights and evaluate."""
    with tempfile.TemporaryDirectory() as tmp:
        td = Path(tmp)
        rows = td / "rows.jsonl"
        _write(
            rows,
            [
                _row(1, _state(1), [10.0, -10.0]),
                _row(1, _state(2), [0.0, 20.0, None]),  # unlabelled action dropped
                _row(2, _state(3), [5.0, None]),  # one labelled action: skipped
                _row(2, _state(4), [5.0, 0.0]),
                # Columns of removed experiments are ignored.
                _row(3, _state(5), [30.0, -30.0], label_p=0.7, stakes="high"),
            ],
        )
        data = load([rows])
        assert data.num_decisions == 4, data.num_decisions
        assert data.a.shape[0] == 8
        assert data.game.unique().numel() == 3
        assert torch.allclose(data.q[:4], torch.tensor([0.1, -0.1, 0.0, 0.2]))

        # npz round trip.
        cache = td / "c.npz"
        save_npz(data, cache)
        back = load([cache])
        for k in ("s", "a", "q", "starts", "chosen", "explore", "game"):
            assert torch.equal(getattr(back, k), getattr(data, k)), k

        # A cache with the columns of removed experiments still loads.
        d = dict(np.load(cache))
        n = len(d["chosen"])
        d.update(
            own=np.zeros(len(d["q"]), np.float32),
            label_p=np.full(n, 0.5, np.float32),
            stakes=np.zeros(n, np.int8),
        )
        legacy = td / "legacy.npz"
        np.savez_compressed(legacy, **d)
        old_back = load([legacy])
        assert torch.equal(old_back.q, data.q)
        assert torch.equal(old_back.s, data.s)

        # Recency weights by rollout_loop iteration (file name itNN_*).
        first, third = td / "it01_self.npz", td / "it03_self.npz"
        save_npz(data, first)
        save_npz(data, third)
        both = load([first, third], recency=0.8)
        assert torch.allclose(both.weight[:4], torch.full((4,), 0.64))
        assert torch.allclose(both.weight[4:], torch.ones(4))

        model = QNetwork(TOTAL_FEATURE_COUNT, [8])
        m = evaluate(model, data, torch.arange(data.num_decisions))
        for k in ("agree", "gain_pts", "vs_uniform_pts", "clairvoyant_pts", "mse", "var"):
            assert k in m, m
    print("synthetic checks: ok")


def check_legacy_layouts() -> None:
    """Check that old-layout data pads with zeros and old-layout nets are refused."""
    with tempfile.TemporaryDirectory() as tmp:
        td = Path(tmp)
        for size, prefix in sorted(LEGACY_STATE_PREFIX.items()):
            na = size - prefix  # action features of this layout (51, or 54 for v7)
            rng = np.random.default_rng(size)
            rows: list[dict[str, Any]] = [
                {
                    "episode": ep,
                    "state_features": rng.random(prefix).round(3).tolist(),
                    "legal_play_action_features": rng.random((2, na)).round(3).tolist(),
                    "legal_play_chosen_index": 0,
                    "q_rollout": [10.0, -10.0],
                }
                for ep in range(3)
            ]
            path = td / f"v{size}.jsonl"
            _write(path, rows)
            data = load([path])
            assert data.s.shape == (3, STATE_FEATURE_COUNT), data.s.shape
            assert data.a.shape == (6, ACTION_FEATURE_COUNT), data.a.shape
            assert not data.s[:, prefix:].any()
            # Missing groups are 0, except what data_upgrade computes (v9 beatability).
            assert na >= BEAT or not data.a[:, na:BEAT].any()
            s0 = torch.tensor(rows[0]["state_features"], dtype=torch.float16)
            assert torch.equal(data.s[0, :prefix], s0)

            # Old "x" cache (up to v6: one full input row per action).
            x = np.concatenate(
                [
                    np.repeat(np.asarray([r["state_features"] for r in rows], dtype=np.float16), 2, 0),
                    np.asarray([a for r in rows for a in r["legal_play_action_features"]], dtype=np.float16),
                ],
                1,
            )
            if na == LEGACY_ACTION_FEATURE_COUNT:
                cache = td / f"x{size}.npz"
                np.savez_compressed(
                    cache,
                    x=x,
                    q=np.zeros(6, np.float32),
                    starts=np.arange(0, 7, 2),
                    chosen=np.zeros(3, np.int64),
                    explore=np.zeros(3, bool),
                )
                back = load([cache])
                assert torch.equal(back.s, data.s)
                assert torch.equal(back.a, data.a)

            # A net of an older layout no longer loads.
            net_path = td / f"net{size}.safetensors"
            export_safetensors(QNetwork(size, [8]), net_path, target_mean=0.0, target_std=1.0, metadata={})
            try:
                load_qnetwork_from_safetensors(net_path, torch.device("cpu"))
            except ValueError:
                pass
            else:
                msg = f"a {size}-input net loaded"
                raise AssertionError(msg)
    print("legacy layout checks: ok")


def check_carried_belief() -> None:
    """Check that a play net with belief inputs carries its belief net, so resuming it needs no --belief-net."""
    torch.manual_seed(3)
    belief = QNetwork(STATE_FEATURE_COUNT, [8], BELIEF_COUNT)
    model = BeliefQNetwork(add_belief_inputs(QNetwork(TOTAL_FEATURE_COUNT, [8])), belief)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "play.safetensors"
        export_play_net(model, path, decisions=1)
        assert carries_belief(path)

        def args(belief_net: str = "") -> argparse.Namespace:
            return argparse.Namespace(hidden="", init_from=str(path), belief_net=belief_net, widen_hidden="")

        resumed = play_net(args(), torch.device("cpu"))
        assert isinstance(resumed, BeliefQNetwork)
        for a, b in zip(resumed.belief.parameters(), belief.parameters(), strict=True):
            assert torch.equal(a, b)
        for a, b in zip(resumed.net.parameters(), model.net.parameters(), strict=True):
            assert torch.equal(a, b)
        try:
            play_net(args(str(path)), torch.device("cpu"))
        except SystemExit:
            pass
        else:
            msg = "--belief-net accepted for a net that carries one"
            raise AssertionError(msg)
        plain = Path(tmp) / "plain.safetensors"
        export_safetensors(model, plain)
        assert not carries_belief(plain)
        try:
            play_net(
                argparse.Namespace(hidden="", init_from=str(plain), belief_net="", widen_hidden=""), torch.device("cpu")
            )
        except SystemExit:
            pass
        else:
            msg = "a belief-input net without its belief loaded"
            raise AssertionError(msg)
    print("carried belief checks: ok")


if __name__ == "__main__":
    check_synthetic()
    check_legacy_layouts()
    check_carried_belief()
