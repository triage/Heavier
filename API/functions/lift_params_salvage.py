"""Deterministic salvage layer for lift parameter extraction.

The LLM in `lift_resolve_params_core` occasionally fails to split a voice
input into fields and instead echoes the whole utterance back as the exercise
name — e.g. "Close grip cable Row 12 reps at 143 pounds" comes back as
`exercise="Close grip cable Row 12 reps at 143 pounds"` with `reps` and
`weight` null. The client then creates an exercise literally named after the
sentence, which is the worst possible outcome: it pollutes the user's exercise
list and loses the numbers.

Quantity phrases like "12 reps" and "at 143 pounds" are perfectly regular, so
we do not need a model to recover them. This module re-reads the *original*
query with regexes and:

  * fills in reps / sets / weight the model left null, and
  * strips quantity phrases out of the exercise name.

It is deliberately conservative:

  * a field the model already filled is never overwritten — the model handles
    written-out numbers ("nine reps"), garbled speech and word order far
    better than a regex can,
  * the exercise name is only rewritten when it still contains a quantity
    keyword ("reps", "pounds", …), i.e. when it is visibly un-parsed — a bare
    number does not qualify, because names like "45 degree back extension"
    contain one legitimately, and
  * if stripping would empty the name, the original name is kept.

Unit and rep/set keywords are listed for the languages the prompt calls out
(English, Spanish, German, Japanese); an input in a language not covered here
simply passes through untouched.
"""
from __future__ import annotations

import re
from typing import TYPE_CHECKING

if TYPE_CHECKING:  # pragma: no cover - import cycle guard, typing only
    from lift_resolve_params_core import LiftParams


# --- Vocabulary -------------------------------------------------------------

#: Words that mark a number as a weight, per language.
WEIGHT_UNITS = (
    r"pounds?|lbs?\.?|kilograms?|kilos?|kgs?|"          # English
    r"libras?|"                                          # Spanish
    r"pfund|kilogramm|"                                  # German
    r"キロ|ポンド"                                        # Japanese
)

#: Words that mark a number as a rep count, per language.
REP_WORDS = (
    r"reps?|repetitions?|"                               # English
    r"repeticiones|repeticion|repetición|"               # Spanish
    r"wiederholungen|"                                   # German
    r"回|レップ"                                          # Japanese
)

#: Words that mark a number as a set count, per language.
SET_WORDS = (
    r"sets?|"                                            # English
    r"series?|serie|"                                    # Spanish
    r"sätze|satz|saetze|"                                # German
    r"セット"                                             # Japanese
)

#: Filler words left behind once a quantity phrase is removed from a name.
_CONNECTORS = (
    r"at|of|for|x|by|and|with|"                          # English
    r"a|de|por|con|y|"                                   # Spanish
    r"bei|von|zu|und|mit"                                # German
)

_NUMBER = r"\d+(?:[.,]\d+)?"

#: "143 pounds", "143 lbs", "80キロ" — a number followed by a weight unit.
WEIGHT_RE = re.compile(rf"({_NUMBER})\s*(?:{WEIGHT_UNITS})", re.IGNORECASE)
#: "12 reps", "10回" — a number followed by a rep word.
REPS_RE = re.compile(rf"({_NUMBER})\s*(?:{REP_WORDS})", re.IGNORECASE)
#: "3 sets of 10" — the rep count follows the set keyword, with no rep word.
REPS_AFTER_SETS_RE = re.compile(
    rf"(?:{SET_WORDS})\s*(?:{_CONNECTORS})?\s*({_NUMBER})", re.IGNORECASE
)
#: "3 sets", "2セット" — a number followed by a set word.
SETS_RE = re.compile(rf"({_NUMBER})\s*(?:{SET_WORDS})", re.IGNORECASE)
#: Anything that looks like a quantity, for scrubbing an exercise name.
#: Bare numbers are deliberately not included — some exercise names legitimately
#: contain one ("45 degree back extension") — they are only trimmed off the end
#: of a name, below.
_QUANTITY_PHRASE_RE = re.compile(
    rf"{_NUMBER}\s*(?:{SET_WORDS})\s*(?:{_CONNECTORS})?\s*{_NUMBER}"
    rf"|{_NUMBER}\s*(?:{WEIGHT_UNITS}|{REP_WORDS}|{SET_WORDS})"
    rf"|(?:{WEIGHT_UNITS}|{REP_WORDS}|{SET_WORDS})\s*(?:{_CONNECTORS})?\s*{_NUMBER}",
    re.IGNORECASE,
)

#: A name still carrying one of these keywords has not been parsed into fields.
#: A digit alone does not qualify, for the same reason as above.
_NAME_IS_UNPARSED_RE = re.compile(
    rf"\b(?:{WEIGHT_UNITS}|{REP_WORDS}|{SET_WORDS})\b|"
    rf"(?:キロ|ポンド|回|レップ|セット)",
    re.IGNORECASE,
)

#: Whitespace, punctuation and orphaned connectors at either end of a name;
#: also a trailing bare number ("cable row at 143" → "cable row").
_JUNK = rf"\s|[,.;:\-–—、。・]|\b(?:{_CONNECTORS})\b"
_LEADING_JUNK_RE = re.compile(rf"^(?:{_JUNK})+", re.IGNORECASE)
_TRAILING_JUNK_RE = re.compile(rf"(?:{_JUNK}|{_NUMBER})+$", re.IGNORECASE)


def _to_float(raw: str) -> float:
    """Parse a captured number, tolerating a comma decimal separator."""
    return float(raw.replace(",", "."))


def extract_weight(query: str) -> float | None:
    """Return the weight explicitly stated in `query`, if any."""
    match = WEIGHT_RE.search(query)
    return _to_float(match.group(1)) if match else None


def extract_reps(query: str) -> int | None:
    """Return the rep count explicitly stated in `query`, if any."""
    match = REPS_RE.search(query) or REPS_AFTER_SETS_RE.search(query)
    return int(_to_float(match.group(1))) if match else None


def extract_sets(query: str) -> int | None:
    """Return the set count explicitly stated in `query`, if any.

    Only the leading-number form ("3 sets") counts: in "sets of 10" the number
    after the keyword is the rep count, not a set count.
    """
    match = SETS_RE.search(query)
    return int(_to_float(match.group(1))) if match else None


def name_looks_unparsed(name: str) -> bool:
    """True when the exercise name still contains quantity text."""
    return bool(_NAME_IS_UNPARSED_RE.search(name))


def strip_quantities(name: str) -> str:
    """Remove quantity phrases and leftover connectors from an exercise name."""
    stripped = _QUANTITY_PHRASE_RE.sub(" ", name)
    # Unit / rep / set keywords whose number has just been removed.
    stripped = re.sub(
        rf"\b(?:{WEIGHT_UNITS}|{REP_WORDS}|{SET_WORDS})\b", " ", stripped,
        flags=re.IGNORECASE,
    )
    stripped = re.sub(r"(?:キロ|ポンド|回|レップ|セット)", " ", stripped)
    stripped = re.sub(r"(?:[,;:、。・]\s*){2,}", ", ", stripped)
    stripped = _LEADING_JUNK_RE.sub("", stripped)
    stripped = _TRAILING_JUNK_RE.sub("", stripped)
    return re.sub(r"\s{2,}", " ", stripped).strip()


def salvage(params: "LiftParams", query: str) -> "LiftParams":
    """Fill null numeric fields and clean the exercise name from `query`.

    Returns a new `LiftParams`; the input is not mutated. Fields the model
    already populated are preserved as-is.
    """
    updates: dict[str, object] = {}

    if params.reps is None:
        reps = extract_reps(query)
        if reps is not None:
            updates["reps"] = reps

    if params.sets is None:
        sets = extract_sets(query)
        if sets is not None:
            updates["sets"] = sets

    if params.weight is None and not params.isBodyweight:
        weight = extract_weight(query)
        if weight is not None:
            updates["weight"] = weight

    if params.exercise and name_looks_unparsed(params.exercise):
        cleaned = strip_quantities(params.exercise)
        if cleaned:
            updates["exercise"] = cleaned

    if not updates:
        return params
    return params.model_copy(update=updates)
