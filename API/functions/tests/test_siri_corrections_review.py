"""Unit tests for the daily Siri correction review: selection, verdicts, batch file, PR text."""
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import pytest

from review_core import Config, Pair, Verdict, batch_name, build_batch, load_config, merge_verdicts, pr_body, select_pairs
from siri_pool import pair_id

CONFIG_PATH = Path(__file__).resolve().parents[2] / "siri_corrections" / "config.json"
T0 = datetime(2026, 11, 1, tzinfo=timezone.utc)
CFG = Config(min_users=1, max_pairs_per_batch=50, model="claude-sonnet-5-5")
VOCAB = ["Weighted Tricep Dip", "Leg Curl", "Beinbeuger", "Bench Press"]


def pair(lang, heard, exercise, *, users=1, days=0):
    return Pair(
        pairId=pair_id(lang, heard, exercise), lang=lang, heard=heard, exercise=exercise,
        users=users, confirmations=users, lastScore=0.9, firstSeen=T0 + timedelta(days=days),
    )


P1 = pair("en", "weighted tricep tip", "Weighted Tricep Dip", days=1)
P2 = pair("de", "Bein Beuger", "Beinbeuger", days=0)


def test_select_filters_and_orders():
    pairs = [
        P1,
        pair("en", "drag curl", "Leg Curl", users=0),           # below min_users
        pair("en", "squad", "Back Squat"),                       # exercise not in vocabulary
        pair("en", "bench press", "Bench Press"),                # heard == exercise, other case
        P2,
    ]
    assert select_pairs(pairs, VOCAB, CFG) == [P2, P1]


def test_select_matches_vocabulary_case_insensitively():
    p = pair("en", "leg curls", "leg curl")
    assert select_pairs([p], VOCAB, CFG) == [p]


def test_select_respects_min_users():
    cfg = CFG.model_copy(update={"min_users": 2})
    assert select_pairs([P1, pair("en", "drag curl", "Leg Curl", users=2)], VOCAB, cfg) == [
        pair("en", "drag curl", "Leg Curl", users=2)
    ]


def test_select_caps_at_max_pairs():
    pairs = [pair("en", f"heard {i}", "Leg Curl", days=i) for i in range(3)]
    cfg = CFG.model_copy(update={"max_pairs_per_batch": 2})
    assert select_pairs(pairs, VOCAB, cfg) == pairs[:2]


def test_merge_verdicts_handles_bad_answers():
    # Review Focus 5: duplicates, unknown ids and missing ids.
    merged = merge_verdicts([P1, P2], [
        Verdict(pairId=P1.pairId, keep=True, reason="t/d confusion"),
        Verdict(pairId=P1.pairId, keep=False, reason="dup"),
        Verdict(pairId="unknown", keep=True, reason="y"),
    ])
    assert merged[P1.pairId].keep is True
    assert merged[P2.pairId] == Verdict(pairId=P2.pairId, keep=False, reason="no verdict")
    assert set(merged) == {P1.pairId, P2.pairId}


def _batch():
    merged = merge_verdicts([P1, P2], [
        Verdict(pairId=P1.pairId, keep=True, reason="t/d confusion"),
        Verdict(pairId=P2.pairId, keep=False, reason="unsure"),
    ])
    return build_batch("2026-11-22-1000", CFG, [P1, P2], merged)


def test_build_batch_shape():
    batch = _batch()
    assert batch["batch"] == "2026-11-22-1000"
    assert batch["min_users"] == 1
    assert batch["model"] == "claude-sonnet-5-5"
    assert batch["considered"] == [{"pairId": P1.pairId, "lang": "en"}, {"pairId": P2.pairId, "lang": "de"}]
    assert [a["pairId"] for a in batch["approve"]] == [P1.pairId]
    assert [d["pairId"] for d in batch["dropped"]] == [P2.pairId]
    assert set(batch["approve"][0]) == {
        "pairId", "lang", "heard", "exercise", "users", "confirmations", "lastScore", "reason"
    }
    assert batch["approve"][0]["reason"] == "t/d confusion"


def test_pr_body_lists_pairs_and_instructions():
    body = pr_body(_batch())
    assert "weighted tricep tip" in body and "Weighted Tricep Dip" in body
    assert "Bein Beuger" in body
    assert "`approve`" in body and "`dropped`" in body
    assert "move" in body.lower()


def test_pr_body_escapes_table_breaking_names():
    p = pair("en", "curl | press", "Leg Curl")
    merged = merge_verdicts([p], [Verdict(pairId=p.pairId, keep=True, reason="a|b")])
    body = pr_body(build_batch("2026-11-22-1000", CFG, [p], merged))
    assert "curl \\| press" in body


def test_config_file_values():
    assert load_config(CONFIG_PATH) == Config(min_users=1, max_pairs_per_batch=50, model="claude-sonnet-5-5")


def test_batch_name_is_utc_minute():
    assert batch_name(datetime(2026, 11, 22, 10, 5, 59, tzinfo=timezone.utc)) == "2026-11-22-1005"
