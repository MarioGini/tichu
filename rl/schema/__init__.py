"""The canonical feature layout shared with Dart (see :mod:`schema.spec`)."""

from rl.schema.spec import (
    ACTION_FEATURE_COUNT,
    ACTION_GROUP,
    ACTION_OFFSET,
    RECEIVED,
    SPEC,
    STATE_FEATURE_COUNT,
    STATE_GROUPS,
    TOTAL_FEATURE_COUNT,
    FeatureGroup,
    FeatureSpec,
    pad_state,
)

__all__ = [
    "ACTION_FEATURE_COUNT",
    "ACTION_GROUP",
    "ACTION_OFFSET",
    "RECEIVED",
    "SPEC",
    "STATE_FEATURE_COUNT",
    "STATE_GROUPS",
    "TOTAL_FEATURE_COUNT",
    "FeatureGroup",
    "FeatureSpec",
    "pad_state",
]
