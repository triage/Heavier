"""Keys and statuses shared by everything that pools Siri mishearings across users.

A pair is one Siri mishearing (`heard` → `exercise`) in one language, as judged
by `exercise_name_correction_check`. Pairs are collected in Firestore, proposed
in a daily review PR, marked trusted or rejected when that PR merges, and the
trusted ones are served to every user who has the exercise. See
docs/superpowers/specs/2026-11-22-siri-correction-review-design.md.

Firestore layout:
    siri_mishearings/{lang}                       {"language": lang}
    siri_mishearings/{lang}/pairs/{pairId}         one pair
    .../pairs/{pairId}/contributors/{key}          one contributor, HMAC of the uid

Names are user content in any language or script: they are compared only after
collapsing whitespace and case-folding, never translated or matched against
word lists.
"""
from __future__ import annotations

import hashlib
import hmac
import re

from name_corrections import clean_name

COLLECTION = "siri_mishearings"
PAIRS = "pairs"
CONTRIBUTORS = "contributors"


class Status:
    """Where a pair is in review. Only `TRUSTED` pairs are served."""

    PENDING = "pending"
    TRUSTED = "trusted"
    REJECTED = "rejected"
    BLOCKED = "blocked"


class Constants:
    # How long a contributor document lives (Firestore TTL on `expiresAt`).
    # Long enough to count one user once across months of retries; after it,
    # only the pair's totals remain, which can't be linked to anyone.
    CONTRIBUTOR_TTL_DAYS = 180


# BCP 47 tags use "-"; some platform APIs hand back "_" instead.
_SUBTAG_SEPARATOR = re.compile(r"[-_]")


def language_key(preferred: str | None) -> str | None:
    """The language a pair is filed under: the primary subtag, lowercased.

    `en-US` and `en-GB` share one key, since Siri mishears a language much the
    same way across regions and a finer key would split one user's own pairs.
    """
    if not isinstance(preferred, str):
        return None
    primary = _SUBTAG_SEPARATOR.split(preferred.strip(), maxsplit=1)[0]
    return primary.lower() or None


def _key_name(name: str) -> str:
    cleaned = clean_name(name)
    return cleaned.casefold() if cleaned else ""


def pair_id(lang: str, heard: str, exercise: str) -> str:
    """Stable document id for a pair, so concurrent writes land on one document."""
    material = "\n".join([lang, _key_name(heard), _key_name(exercise)])
    return hashlib.sha256(material.encode("utf-8")).hexdigest()


def contributor_key(uid: str, secret: str) -> str:
    """Counts a user once per pair without storing their uid."""
    return hmac.new(secret.encode("utf-8"), uid.encode("utf-8"), hashlib.sha256).hexdigest()
