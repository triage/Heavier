"""Unit tests for siri_pool_store.next_pair_fields: how one confirmation changes a pair."""
from datetime import datetime, timezone

import pytest

from siri_pool_store import next_pair_fields

NOW = datetime(2026, 11, 22, tzinfo=timezone.utc)
LATER = datetime(2026, 11, 23, tzinfo=timezone.utc)


def test_new_pair_starts_pending_with_one_user():
    doc = next_pair_fields(None, heard="tricep tip", exercise="Tricep Dip", new_contributor=True, score=0.9, now=NOW)
    assert doc["status"] == "pending"
    assert (doc["heard"], doc["exercise"]) == ("tricep tip", "Tricep Dip")
    assert (doc["users"], doc["confirmations"]) == (1, 1)
    assert doc["firstSeen"] == doc["lastSeen"] == NOW
    assert doc["lastScore"] == 0.9


def test_repeat_contributor_counts_confirmation_not_user():
    first = next_pair_fields(None, heard="a", exercise="b", new_contributor=True, score=None, now=NOW)
    doc = next_pair_fields(first, heard="a", exercise="b", new_contributor=False, score=0.7, now=LATER)
    assert (doc["users"], doc["confirmations"]) == (1, 2)
    assert (doc["firstSeen"], doc["lastSeen"]) == (NOW, LATER)
    assert doc["lastScore"] == 0.7


def test_new_contributor_adds_a_user():
    first = next_pair_fields(None, heard="a", exercise="b", new_contributor=True, score=None, now=NOW)
    doc = next_pair_fields(first, heard="a", exercise="b", new_contributor=True, score=None, now=LATER)
    assert (doc["users"], doc["confirmations"]) == (2, 2)


@pytest.mark.parametrize("status", ["trusted", "rejected", "blocked"])
def test_reviewed_status_is_preserved(status):
    existing = next_pair_fields(None, heard="a", exercise="b", new_contributor=True, score=None, now=NOW) | {
        "status": status,
        "reviewedBatch": "2026-11-21",
    }
    doc = next_pair_fields(existing, heard="a", exercise="b", new_contributor=True, score=None, now=LATER)
    assert doc["status"] == status
    assert doc["reviewedBatch"] == "2026-11-21"


def test_pair_created_by_apply_counts_from_zero():
    # apply creates hand-approved pairs with users 0; a later confirmation counts normally.
    existing = {"heard": "a", "exercise": "b", "status": "trusted", "users": 0, "confirmations": 0}
    doc = next_pair_fields(existing, heard="a", exercise="b", new_contributor=True, score=None, now=NOW)
    assert (doc["users"], doc["confirmations"]) == (1, 1)
    assert doc["firstSeen"] == NOW


# --- record_judged_pairs against a minimal in-memory Firestore --------------

import sys
from types import ModuleType, SimpleNamespace
from unittest.mock import patch

from exercise_name_correction_check_core import AttemptJudgement
from siri_pool import pair_id
from siri_pool_store import record_judged_pairs


class _Snap:
    def __init__(self, data):
        self._data = data
        self.exists = data is not None

    def to_dict(self):
        return dict(self._data)


class _Doc:
    def __init__(self, store, path):
        self.store, self.path = store, path

    def collection(self, name):
        return _Col(self.store, self.path + (name,))

    def get(self, transaction=None):
        return _Snap(self.store.get(self.path))

    def set(self, data, merge=False):
        self.store[self.path] = {**self.store.get(self.path, {}), **data} if merge else dict(data)


class _Col:
    def __init__(self, store, path):
        self.store, self.path = store, path

    def document(self, name):
        return _Doc(self.store, self.path + (name,))


class _Txn:
    def set(self, ref, data):
        ref.set(data)


class _DB:
    def __init__(self):
        self.store = {}

    def collection(self, name):
        return _Col(self.store, (name,))

    def transaction(self):
        return _Txn()


@pytest.fixture
def fake_firestore():
    module = ModuleType("firebase_admin")
    module.firestore = SimpleNamespace(transactional=lambda fn: fn)
    with patch.dict(sys.modules, {"firebase_admin": module}):
        yield _DB()


def _pair(db, heard):
    return db.store.get(("siri_mishearings", "en", "pairs", pair_id("en", heard, "Leg Curl")))


def test_records_only_mishearings(fake_firestore):
    db = fake_firestore
    record_judged_pairs(db, lang="en", contributor="c1", exercise="Leg Curl", now=NOW, judgements=[
        AttemptJudgement(heard_name="drag curl", is_mishearing=True, score=0.9),
        AttemptJudgement(heard_name="bicep curl", is_mishearing=False, score=0.1),
    ])
    assert _pair(db, "drag curl")["users"] == 1
    assert _pair(db, "bicep curl") is None
    assert db.store[("siri_mishearings", "en")] == {"language": "en"}


def test_same_contributor_counted_once(fake_firestore):
    db = fake_firestore
    judged = [AttemptJudgement(heard_name="drag curl", is_mishearing=True)]
    record_judged_pairs(db, lang="en", contributor="c1", exercise="Leg Curl", judgements=judged, now=NOW)
    record_judged_pairs(db, lang="en", contributor="c1", exercise="Leg Curl", judgements=judged, now=LATER)
    record_judged_pairs(db, lang="en", contributor="c2", exercise="Leg Curl", judgements=judged, now=LATER)
    pair = _pair(db, "drag curl")
    assert (pair["users"], pair["confirmations"]) == (2, 3)


def test_contributor_doc_expires(fake_firestore):
    db = fake_firestore
    record_judged_pairs(db, lang="en", contributor="c1", exercise="Leg Curl", now=NOW,
                        judgements=[AttemptJudgement(heard_name="drag curl", is_mishearing=True)])
    path = ("siri_mishearings", "en", "pairs", pair_id("en", "drag curl", "Leg Curl"), "contributors", "c1")
    assert (db.store[path]["expiresAt"] - NOW).days == 180
