"""Record judged Siri mishearings in Firestore for the daily review.

`exercise_name_correction_check` calls `record_judged_pairs` when the app has
opted in to pooling. Each attempt judged a mishearing adds one confirmation to
its pair (`siri_pool` explains the layout). A user counts once per pair, via a
contributor document keyed by an HMAC of their uid. New pairs start `pending`;
the review PR and the apply workflow move them on from there.
"""
from __future__ import annotations

from datetime import datetime, timedelta
from typing import Any

from exercise_name_correction_check_core import AttemptJudgement
from siri_pool import COLLECTION, CONTRIBUTORS, PAIRS, Constants, Status, pair_id


def next_pair_fields(
    existing: dict[str, Any] | None,
    *,
    heard: str,
    exercise: str,
    new_contributor: bool,
    score: float | None,
    now: datetime,
) -> dict[str, Any]:
    """The pair document after one more confirmation.

    A reviewed status (trusted, rejected, blocked) is kept: only the review PR
    changes it. Counts still grow, so the next reviewer sees them.
    """
    doc = dict(existing or {})
    doc["heard"] = doc.get("heard") or heard
    doc["exercise"] = doc.get("exercise") or exercise
    doc["status"] = doc.get("status") or Status.PENDING
    doc["users"] = doc.get("users", 0) + (1 if new_contributor else 0)
    doc["confirmations"] = doc.get("confirmations", 0) + 1
    doc["firstSeen"] = doc.get("firstSeen") or now
    doc["lastSeen"] = now
    doc["lastScore"] = score
    return doc


def record_judged_pairs(
    db: Any,
    *,
    lang: str,
    contributor: str,
    exercise: str,
    judgements: list[AttemptJudgement],
    now: datetime,
) -> None:
    """Add a confirmation to each pair judged a mishearing, one transaction per pair."""
    from firebase_admin import firestore

    mishearings = [j for j in judgements if j.is_mishearing]
    if not mishearings:
        return

    language_ref = db.collection(COLLECTION).document(lang)
    language_ref.set({"language": lang}, merge=True)

    @firestore.transactional
    def confirm(transaction: Any, judgement: AttemptJudgement) -> None:
        pair_ref = language_ref.collection(PAIRS).document(pair_id(lang, judgement.heard_name, exercise))
        contributor_ref = pair_ref.collection(CONTRIBUTORS).document(contributor)
        # Firestore transactions need every read before the first write.
        contributor_snapshot = contributor_ref.get(transaction=transaction)
        pair_snapshot = pair_ref.get(transaction=transaction)
        new_contributor = not contributor_snapshot.exists
        if new_contributor:
            transaction.set(contributor_ref, {
                "firstSeen": now,
                "expiresAt": now + timedelta(days=Constants.CONTRIBUTOR_TTL_DAYS),
            })
        transaction.set(pair_ref, next_pair_fields(
            pair_snapshot.to_dict() if pair_snapshot.exists else None,
            heard=judgement.heard_name,
            exercise=exercise,
            new_contributor=new_contributor,
            score=judgement.score,
            now=now,
        ))

    for judgement in mishearings:
        confirm(db.transaction(), judgement)
