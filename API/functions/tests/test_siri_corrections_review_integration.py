"""Integration test for the Siri correction review call (real Claude; skipped without ANTHROPIC_API_KEY).

Covers several languages and scripts, and pairs that must be dropped because
they name a different exercise or variant rather than a mishearing.
"""
import os
from datetime import datetime, timezone
from pathlib import Path

import pytest

from review_core import Pair, load_config, merge_verdicts, review_with_claude
from siri_pool import pair_id

CONFIG = Path(__file__).resolve().parents[2] / "siri_corrections" / "config.json"

pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(not os.environ.get("ANTHROPIC_API_KEY"), reason="ANTHROPIC_API_KEY not set"),
]


def pair(lang, heard, exercise):
    return Pair(pairId=pair_id(lang, heard, exercise), lang=lang, heard=heard, exercise=exercise,
                users=1, confirmations=1, lastScore=0.8, firstSeen=datetime(2026, 11, 1, tzinfo=timezone.utc))


def test_review_keeps_mishearings_and_drops_different_exercises():
    pairs = [
        pair("en", "weighted tricep tip", "Weighted Tricep Dip"),   # keep
        pair("es", "press de banca inclinada", "Press de banca"),    # drop: incline is a different variant
        pair("de", "Bein Beuger", "Beinbeuger"),                     # keep
        pair("ja", "レッグカール", "レッグプレス"),                    # drop: curl vs press
        pair("ru", "становая тяга сумо", "становая тяга"),            # drop: sumo is a variant
    ]
    verdicts = merge_verdicts(pairs, review_with_claude(pairs, load_config(CONFIG).model))
    assert [verdicts[p.pairId].keep for p in pairs] == [True, False, True, False, False], {
        p.heard: verdicts[p.pairId].reason for p in pairs
    }
    assert all(verdicts[p.pairId].reason != "no verdict" for p in pairs)
