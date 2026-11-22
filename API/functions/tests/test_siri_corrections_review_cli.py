"""Unit tests for review.py: the daily run around review_core (no Firestore, no Claude)."""
import json
from datetime import date, datetime, timezone
from types import SimpleNamespace

import pytest

import review
from review_core import Config, Pair, Verdict
from siri_pool import pair_id

NOW = datetime(2026, 11, 22, 10, 0, 7, tzinfo=timezone.utc)
CFG = Config(min_users=1, max_pairs_per_batch=50, model="claude-sonnet-5-5")
P1 = Pair(pairId=pair_id("en", "weighted tricep tip", "Weighted Tricep Dip"), lang="en",
          heard="weighted tricep tip", exercise="Weighted Tricep Dip", users=1, confirmations=2,
          lastScore=0.9, firstSeen=datetime(2026, 11, 1, tzinfo=timezone.utc))


def _run(tmp_path, *, pairs, dry_run=False, reviewer=None, now=NOW):
    calls = []

    def fake_reviewer(selected, model):
        calls.append((selected, model))
        return [Verdict(pairId=p.pairId, keep=True, reason="sounds alike") for p in selected]

    path = review.run(
        db=object(), now=now, config=CFG, out_dir=tmp_path / "batches", body_path=tmp_path / "body.md",
        dry_run=dry_run, reviewer=reviewer or fake_reviewer,
        vocabulary_loader=lambda: ["Weighted Tricep Dip"], pairs_loader=lambda db: pairs,
    )
    return path, calls


def test_run_writes_batch_named_by_date(tmp_path):
    path, calls = _run(tmp_path, pairs=[P1])
    assert path == tmp_path / "batches" / "2026-11-22-1000.json"
    batch = json.loads(path.read_text(encoding="utf-8"))
    assert [a["heard"] for a in batch["approve"]] == ["weighted tricep tip"]
    assert "weighted tricep tip" in (tmp_path / "body.md").read_text(encoding="utf-8")
    assert calls[0][1] == "claude-sonnet-5-5"


def test_run_keeps_non_ascii_readable(tmp_path):
    p = P1.model_copy(update={"heard": "レッグカーブ", "exercise": "Weighted Tricep Dip"})
    path, _ = _run(tmp_path, pairs=[p])
    assert "レッグカーブ" in path.read_text(encoding="utf-8")


def test_run_returns_none_when_nothing_selected(tmp_path):
    path, calls = _run(tmp_path, pairs=[P1.model_copy(update={"exercise": "Unknown Exercise"})])
    assert path is None
    assert calls == []
    assert not (tmp_path / "batches").exists()
    assert not (tmp_path / "body.md").exists()


def test_dry_run_writes_nothing_and_prints(tmp_path, capsys):
    path, _ = _run(tmp_path, pairs=[P1], dry_run=True)
    assert path is None
    assert not (tmp_path / "batches").exists()
    assert not (tmp_path / "body.md").exists()
    out = capsys.readouterr().out
    assert '"batch": "2026-11-22-1000"' in out
    assert "### Approve" in out


def test_load_pending_pairs_reads_every_language():
    def doc(data):
        return SimpleNamespace(id=data["pairId"], to_dict=lambda: {k: v for k, v in data.items() if k != "pairId"})

    class Query:
        def __init__(self, docs):
            self.docs = docs

        def where(self, *, filter):
            assert (filter.field_path, filter.op_string, filter.value) == ("status", "==", "pending")
            return self

        def stream(self):
            return iter(self.docs)

    en = {"pairId": P1.pairId, "heard": P1.heard, "exercise": P1.exercise, "users": 1, "confirmations": 2,
          "lastScore": 0.9, "firstSeen": P1.firstSeen, "status": "pending"}
    languages = [
        SimpleNamespace(id="en", reference=SimpleNamespace(collection=lambda name: Query([doc(en)]))),
        SimpleNamespace(id="de", reference=SimpleNamespace(collection=lambda name: Query([]))),
    ]
    db = SimpleNamespace(collection=lambda name: SimpleNamespace(stream=lambda: iter(languages)))
    assert review.load_pending_pairs(db) == [P1]


def test_project_id_from_firebaserc(tmp_path, monkeypatch):
    import firebase_setup

    rc = tmp_path / ".firebaserc"
    rc.write_text('{"projects": {"default": "proj-x"}}', encoding="utf-8")
    monkeypatch.delenv("GOOGLE_CLOUD_PROJECT", raising=False)
    assert firebase_setup.project_id(rc) == "proj-x"
    monkeypatch.setenv("GOOGLE_CLOUD_PROJECT", "proj-y")
    assert firebase_setup.project_id(rc) == "proj-y"


def test_second_run_same_day_gets_its_own_batch(tmp_path):
    first, _ = _run(tmp_path, pairs=[P1])
    second, _ = _run(tmp_path, pairs=[P1], now=NOW.replace(hour=15, minute=30))
    assert (first.name, second.name) == ("2026-11-22-1000.json", "2026-11-22-1530.json")
    assert first.exists() and second.exists()


def test_never_overwrites_an_existing_batch(tmp_path):
    first, _ = _run(tmp_path, pairs=[P1])
    before = first.read_text(encoding="utf-8")
    with pytest.raises(FileExistsError):
        _run(tmp_path, pairs=[P1])
    assert first.read_text(encoding="utf-8") == before
