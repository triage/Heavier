"""Apply a merged Siri correction batch: approve → trusted, the rest of `considered` → rejected.

The batch file is the owner's approval, hand-edited in review, so it is
validated in full before anything is written: one bad entry and nothing in
the batch is applied. A `blocked` pair is never changed here. Re-applying a
batch is harmless.
"""
from __future__ import annotations

import sys
from pathlib import Path
from typing import Any, Protocol

from pydantic import BaseModel

FUNCTIONS_DIR = Path(__file__).resolve().parent.parent / "functions"
if str(FUNCTIONS_DIR) not in sys.path:
    sys.path.insert(0, str(FUNCTIONS_DIR))

from siri_pool import COLLECTION, PAIRS, Status, pair_id  # noqa: E402


class BatchError(ValueError):
    """The batch file is malformed; nothing from it was applied."""


class Update(BaseModel):
    pairId: str
    lang: str
    heard: str | None = None
    exercise: str | None = None
    status: str


class PairStore(Protocol):
    def get(self, lang: str, pid: str) -> dict[str, Any] | None: ...

    def upsert(self, lang: str, pid: str, fields: dict[str, Any]) -> None: ...


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise BatchError(message)


def validate_batch(batch: Any) -> None:
    """Raise `BatchError` unless the batch is exactly what review.py writes, edited only as the PR allows."""
    _require(isinstance(batch, dict), "batch must be an object")
    for key in ("batch", "considered", "approve", "dropped"):
        _require(key in batch, f"missing key: {key}")
    _require(isinstance(batch["batch"], str) and bool(batch["batch"]), "batch must be a non-empty string")
    for key in ("considered", "approve", "dropped"):
        _require(isinstance(batch[key], list), f"{key} must be a list")

    considered: dict[str, str] = {}
    for item in batch["considered"]:
        _require(isinstance(item, dict) and isinstance(item.get("pairId"), str)
                 and isinstance(item.get("lang"), str), "each considered entry needs pairId and lang")
        considered[item["pairId"]] = item["lang"]

    for key in ("approve", "dropped"):
        for e in batch[key]:
            _require(isinstance(e, dict), f"each {key} entry must be an object")
            for field in ("pairId", "lang", "heard", "exercise"):
                _require(isinstance(e.get(field), str) and bool(e[field]), f"{key} entry missing {field}")
            _require(e["pairId"] == pair_id(e["lang"], e["heard"], e["exercise"]),
                     f"{key} entry {e['pairId'][:12]}… doesn't match its lang/heard/exercise")
            _require(considered.get(e["pairId"]) == e["lang"],
                     f"{key} entry {e['pairId'][:12]}… isn't in considered")


def plan_updates(batch: dict, current_status: dict[str, str | None]) -> list[Update]:
    """What applying the batch changes. Pairs whose current status is blocked are left out."""
    approved = {e["pairId"]: e for e in batch["approve"]}
    dropped = {e["pairId"]: e for e in batch["dropped"]}
    updates: list[Update] = []
    for item in batch["considered"]:
        pid = item["pairId"]
        if current_status.get(pid) == Status.BLOCKED:
            continue
        entry = approved.get(pid)
        if entry is not None:
            updates.append(Update(pairId=pid, lang=item["lang"], heard=entry["heard"],
                                  exercise=entry["exercise"], status=Status.TRUSTED))
        else:
            # Names are known when it's still in `dropped`; not when the
            # reviewer deleted its `approve` entry.
            names = dropped.get(pid, {})
            updates.append(Update(pairId=pid, lang=item["lang"], heard=names.get("heard"),
                                  exercise=names.get("exercise"), status=Status.REJECTED))
    return updates


def apply_batch(store: PairStore, batch: Any, batch_name: str) -> int:
    """Validate, then write every update. Returns the number of pairs written."""
    validate_batch(batch)
    existing = {item["pairId"]: store.get(item["lang"], item["pairId"]) for item in batch["considered"]}
    statuses = {pid: (doc or {}).get("status") for pid, doc in existing.items()}
    written = 0
    for update in plan_updates(batch, statuses):
        fields: dict[str, Any] = {"status": update.status, "reviewedBatch": batch_name}
        if existing[update.pairId] is None:
            if update.status != Status.TRUSTED:
                continue  # nothing to reject
            # Approved by hand before anyone confirmed it here: counts start at zero.
            fields |= {"heard": update.heard, "exercise": update.exercise, "users": 0, "confirmations": 0}
        store.upsert(update.lang, update.pairId, fields)
        written += 1
    return written


class FirestorePairs:
    """`PairStore` over `siri_mishearings/{lang}/pairs/{pairId}`."""

    def __init__(self, db: Any) -> None:
        self.db = db

    def _ref(self, lang: str, pid: str) -> Any:
        return self.db.collection(COLLECTION).document(lang).collection(PAIRS).document(pid)

    def get(self, lang: str, pid: str) -> dict[str, Any] | None:
        snapshot = self._ref(lang, pid).get()
        return snapshot.to_dict() if snapshot.exists else None

    def upsert(self, lang: str, pid: str, fields: dict[str, Any]) -> None:
        self.db.collection(COLLECTION).document(lang).set({"language": lang}, merge=True)
        self._ref(lang, pid).set(fields, merge=True)
