"""Loader for the canonical feature layout shared with Dart.

This module reads ``feature_spec.json`` and exposes typed constants that are
the single source of truth for the Python side. The same file is consumed by
the Dart side (see ``lib/agents/nn/feature_encoder.dart`` and the schema test
under ``test/agents/feature_layout_test.dart``).

Adding or renaming a feature: edit ``feature_spec.json`` only, then run the
Dart layout test — it will fail loudly if Dart drifts from the spec.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np

_SPEC_PATH = Path(__file__).resolve().parent / "feature_spec.json"


@dataclass(frozen=True)
class FeatureGroup:
    """A named block of consecutive features in the full feature vector."""

    name: str
    offset: int
    size: int
    feature_names: tuple[str, ...]

    def index(self, name: str) -> int:
        """Return the absolute index of a feature within the full vector.

        Args:
            name: The feature's name within this group.

        Returns:
            Its index in the full feature vector.

        """
        return self.offset + self.feature_names.index(name)


@dataclass(frozen=True)
class FeatureSpec:
    """The feature layout: its version and its groups in order."""

    version: int
    groups: tuple[FeatureGroup, ...]
    total: int

    def group(self, name: str) -> FeatureGroup:
        """Return the group called ``name``.

        Args:
            name: The group's name in ``feature_spec.json``.

        Returns:
            The group.

        Raises:
            KeyError: There is no such group.

        """
        for g in self.groups:
            if g.name == name:
                return g
        msg = f"unknown feature group: {name}"
        raise KeyError(msg)


def _load() -> FeatureSpec:
    with _SPEC_PATH.open("r", encoding="utf-8") as fh:
        raw = json.load(fh)

    offset = 0
    groups: list[FeatureGroup] = []
    for g in raw["groups"]:
        size = int(g["size"])
        names = tuple(g["features"])
        if len(names) != size:
            msg = f"feature_spec group '{g['name']}': size={size} but {len(names)} feature names listed"
            raise ValueError(msg)
        groups.append(FeatureGroup(name=g["name"], offset=offset, size=size, feature_names=names))
        offset += size

    return FeatureSpec(version=int(raw["version"]), groups=tuple(groups), total=offset)


SPEC = _load()

ACTION_GROUP = SPEC.group("action")

# Every group before "action" is part of the per-decision state prefix.
STATE_GROUPS = tuple(g for g in SPEC.groups if g.name != "action")

ACTION_FEATURE_COUNT = ACTION_GROUP.size
ACTION_OFFSET = ACTION_GROUP.offset
STATE_FEATURE_COUNT = ACTION_OFFSET
# One-hot schupf cards received from left, partner, right: the call features after the state (Dart callFeatures).
RECEIVED = 3 * 56
TOTAL_FEATURE_COUNT = SPEC.total

# Action features of the layouts up to v6; v7 appends the claim analysis of
# the hand after the action, so they are a prefix of the current action part.
LEGACY_ACTION_FEATURE_COUNT = 51

# Older data layouts (training caches; nets of older layouts are not
# supported), by row width -> length of their state prefix. Each layout is
# the current one with later groups missing at the end of the state prefix:
# v4 (252: before `history`), v5 (318: before `turn`), v6 (319: before
# `claim` / `received`) with the first LEGACY_ACTION_FEATURE_COUNT action
# features; v7 (376: before `passed`) and v8 (427: before
# `partner_signal`) with 54 of them; v9 (431): the v8 state with all of them.
LEGACY_STATE_PREFIX = {
    SPEC.group(g).offset + LEGACY_ACTION_FEATURE_COUNT: SPEC.group(g).offset for g in ("history", "turn", "claim")
}
# Action features of the v7-v8 layouts (before the v9 beatability group).
V8_ACTION_FEATURE_COUNT = 54
LEGACY_STATE_PREFIX[SPEC.group("passed").offset + V8_ACTION_FEATURE_COUNT] = SPEC.group("passed").offset
V9_STATE_FEATURE_COUNT = SPEC.group("partner_signal").offset
LEGACY_STATE_PREFIX[V9_STATE_FEATURE_COUNT + V8_ACTION_FEATURE_COUNT] = V9_STATE_FEATURE_COUNT
LEGACY_STATE_PREFIX[V9_STATE_FEATURE_COUNT + ACTION_FEATURE_COUNT] = V9_STATE_FEATURE_COUNT


def _pad(rows: np.ndarray, width: int) -> np.ndarray:
    out = np.zeros((rows.shape[0], width), dtype=rows.dtype)
    out[:, : rows.shape[1]] = rows
    return out


def pad_state(s: np.ndarray) -> np.ndarray:
    """State-feature rows in the current layout.

    Rows of an older layout (fewer columns) get zeros for the missing
    trailing groups (e.g. ``off_turn`` = 0: data recorded before out-of-turn
    bombs existed; the v7 claim / received groups).

    Args:
        s: State-feature rows (N, width).

    Returns:
        ``s`` itself when it is current, else a zero-padded copy.

    Raises:
        ValueError: ``s`` has the width of no known layout.

    """
    n = s.shape[1]
    if n == STATE_FEATURE_COUNT:
        return s
    if n not in LEGACY_STATE_PREFIX.values():
        msg = f"state rows have {n} features, expected {STATE_FEATURE_COUNT}"
        raise ValueError(msg)
    return _pad(s, STATE_FEATURE_COUNT)


def pad_action(a: np.ndarray) -> np.ndarray:
    """Action-feature rows in the current layout.

    Rows of an older layout (51 columns up to v6, 54 in v7-v8) get zeros for
    the later action features.

    Args:
        a: Action-feature rows (N, width).

    Returns:
        ``a`` itself when it is current, else a zero-padded copy.

    Raises:
        ValueError: ``a`` has the width of no known layout.

    """
    n = a.shape[1]
    if n == ACTION_FEATURE_COUNT:
        return a
    if n not in {LEGACY_ACTION_FEATURE_COUNT, V8_ACTION_FEATURE_COUNT}:
        msg = f"action rows have {n} features, expected {ACTION_FEATURE_COUNT}"
        raise ValueError(msg)
    return _pad(a, ACTION_FEATURE_COUNT)
