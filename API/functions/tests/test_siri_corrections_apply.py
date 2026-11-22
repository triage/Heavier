"""Unit tests for applying a merged Siri correction batch to Firestore."""
import copy

import pytest

from apply_core import BatchError, Update, apply_batch, plan_updates, validate_batch
from siri_pool import pair_id


def entry(lang, heard, exercise, reason="r"):
    return {"pairId": pair_id(lang, heard, exercise), "lang": lang, "heard": heard, "exercise": exercise,
            "users": 1, "confirmations": 1, "lastScore": None, "reason": reason}


A = entry("en", "weighted tricep tip", "Weighted Tricep Dip")
B = entry("de", "Bein Beuger", "Beinbeuger")


def batch(approve=(A,), dropped=(B,)):
    approve, dropped = list(approve), list(dropped)
    return {"batch": "2026-11-22", "min_users": 1, "model": "m",
            "considered": [{"pairId": e["pairId"], "lang": e["lang"]} for e in approve + dropped],
            "approve": copy.deepcopy(approve), "dropped": copy.deepcopy(dropped)}


def test_plan_approves_and_rejects():
    updates = plan_updates(batch(), {})
    assert updates == [
        Update(pairId=A["pairId"], lang="en", heard=A["heard"], exercise=A["exercise"], status="trusted"),
        Update(pairId=B["pairId"], lang="de", heard=B["heard"], exercise=B["exercise"], status="rejected"),
    ]


def test_plan_entry_moved_from_dropped_to_approve_is_trusted():
    b = batch(approve=(A, B), dropped=())
    assert {u.pairId: u.status for u in plan_updates(b, {})} == {A["pairId"]: "trusted", B["pairId"]: "trusted"}


def test_plan_entry_deleted_from_approve_is_rejected():
    # The reviewer deleted A's approve entry, as the PR tells them to.
    b = batch()
    b["approve"] = []
    validate_batch(b)
    updates = plan_updates(b, {})
    assert {u.pairId: u.status for u in updates} == {A["pairId"]: "rejected", B["pairId"]: "rejected"}
    assert next(u for u in updates if u.pairId == A["pairId"]).lang == "en"


def test_plan_never_touches_blocked():
    updates = plan_updates(batch(), {A["pairId"]: "blocked"})
    assert [u.pairId for u in updates] == [B["pairId"]]


def test_validate_accepts_good_batch():
    validate_batch(batch())


def test_validate_rejects_tampered_pair_id():
    # Review Focus 3: heard edited by hand, pairId left as it was.
    b = batch()
    b["approve"][0]["heard"] = "something else"
    with pytest.raises(BatchError):
        validate_batch(b)


@pytest.mark.parametrize("key", ["batch", "considered", "approve", "dropped"])
def test_validate_rejects_missing_keys(key):
    b = batch()
    del b[key]
    with pytest.raises(BatchError):
        validate_batch(b)


def test_validate_rejects_approve_outside_considered():
    b = batch()
    b["considered"] = [{"pairId": B["pairId"], "lang": "de"}]
    with pytest.raises(BatchError):
        validate_batch(b)


def test_validate_rejects_wrong_types():
    b = batch()
    b["approve"] = "not a list"
    with pytest.raises(BatchError):
        validate_batch(b)


class FakeDB:
    """The PairStore interface over a dict keyed by (lang, pairId); counts writes."""

    def __init__(self, pairs=None):
        self.pairs = dict(pairs or {})
        self.writes = 0

    def get(self, lang, pid):
        return self.pairs.get((lang, pid))

    def upsert(self, lang, pid, fields):
        self.writes += 1
        self.pairs[(lang, pid)] = {**self.pairs.get((lang, pid), {}), **fields}


def test_apply_writes_nothing_on_invalid_batch():
    db = FakeDB()
    b = batch()
    b["approve"][0]["exercise"] = "Edited"
    with pytest.raises(BatchError):
        apply_batch(db, b, "2026-11-22")
    assert db.writes == 0


def test_apply_is_idempotent():
    db = FakeDB({("en", A["pairId"]): {"status": "pending", "users": 3, "confirmations": 4}})
    apply_batch(db, batch(), "2026-11-22")
    first = copy.deepcopy(db.pairs)
    apply_batch(db, batch(), "2026-11-22")
    assert db.pairs == first
    assert db.pairs[("en", A["pairId"])] == {"status": "trusted", "users": 3, "confirmations": 4,
                                              "reviewedBatch": "2026-11-22"}


def test_apply_skips_rejecting_a_missing_pair():
    # A rejected pair that isn't in Firestore has nothing to mark; don't create it.
    db = FakeDB()
    apply_batch(db, batch(approve=()), "2026-11-22")
    assert ("de", B["pairId"]) not in db.pairs


def test_apply_creates_missing_trusted_pair():
    db = FakeDB()
    assert apply_batch(db, batch(dropped=()), "2026-11-22") == 1
    doc = db.pairs[("en", A["pairId"])]
    assert (doc["status"], doc["users"], doc["confirmations"]) == ("trusted", 0, 0)
    assert (doc["heard"], doc["exercise"]) == (A["heard"], A["exercise"])


# --- apply.py CLI -------------------------------------------------------------

import json
from unittest.mock import patch

import apply as apply_cli


def test_cli_rejects_bad_file_before_touching_firestore(tmp_path):
    good = tmp_path / "2026-11-22.json"
    good.write_text(json.dumps(batch()), encoding="utf-8")
    bad = tmp_path / "2026-11-23.json"
    b = batch()
    b["approve"][0]["heard"] = "tampered"
    bad.write_text(json.dumps(b), encoding="utf-8")
    with patch.object(apply_cli, "_store") as store:
        assert apply_cli.main([str(good), str(bad)]) == 1
    store.assert_not_called()


def test_cli_rejects_invalid_json(tmp_path):
    bad = tmp_path / "2026-11-22.json"
    bad.write_text("{not json", encoding="utf-8")
    with patch.object(apply_cli, "_store") as store:
        assert apply_cli.main([str(bad)]) == 1
    store.assert_not_called()


def test_cli_applies_each_file_named_by_stem(tmp_path):
    good = tmp_path / "2026-11-22.json"
    good.write_text(json.dumps(batch()), encoding="utf-8")
    db = FakeDB({("en", A["pairId"]): {"status": "pending"}, ("de", B["pairId"]): {"status": "pending"}})
    with patch.object(apply_cli, "_store", return_value=db):
        assert apply_cli.main([str(good)]) == 0
    assert db.pairs[("en", A["pairId"])]["reviewedBatch"] == "2026-11-22"
    assert db.pairs[("de", B["pairId"])]["status"] == "rejected"
