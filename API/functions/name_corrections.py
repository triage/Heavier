"""The user's learned Siri exercise-name corrections, as sent by the app.

When Siri mis-hears an exercise ("leg curl" heard as "drag curl") and the user
retries until a lift is recorded, the app asks `exercise_name_correction_check`
whether each failed attempt was a mishearing. The ones judged yes are stored
on the device (Core Data, synced over iCloud) and sent back with later Siri
requests as `name_corrections`, so the resolvers can map the misheard name to
the exercise the user meant.

Names are user content in any language or script. They are compared only
case-insensitively and never translated or matched against word lists.
"""
from __future__ import annotations

from typing import Any

from pydantic import BaseModel


class Constants:
    # Most corrections a request may carry. The app sends its most recent ones;
    # a user who has taught Siri more than this many is far outside normal use,
    # and every one of them adds prompt tokens to each Siri request.
    MAX_CORRECTIONS = 50
    # Longest name accepted on either side of a correction. Exercise names are
    # a few words; anything longer is not a name and is dropped.
    MAX_NAME_LENGTH = 100


class NameCorrection(BaseModel):
    """`heard` is what Siri transcribed; `exercise` is the user's exercise it meant."""

    heard: str
    exercise: str


def clean_name(value: Any) -> str | None:
    """Whitespace-collapsed name, or None when it is not a usable name."""
    if not isinstance(value, str):
        return None
    name = " ".join(value.split())
    if not name or len(name) > Constants.MAX_NAME_LENGTH:
        return None
    return name


def parse_name_corrections(raw: Any) -> list[NameCorrection]:
    """Validate the optional `name_corrections` request field.

    Malformed entries are dropped rather than failing the request: this is a
    hint for name resolution, and an old or buggy client must still get its
    lift parsed.
    """
    if not isinstance(raw, list):
        return []
    corrections: list[NameCorrection] = []
    seen: set[str] = set()
    for item in raw:
        if not isinstance(item, dict):
            continue
        heard = clean_name(item.get("heard"))
        exercise = clean_name(item.get("exercise"))
        if heard is None or exercise is None:
            continue
        key = heard.casefold()
        if key == exercise.casefold() or key in seen:
            continue
        seen.add(key)
        corrections.append(NameCorrection(heard=heard, exercise=exercise))
        if len(corrections) >= Constants.MAX_CORRECTIONS:
            break
    return corrections


def correction_for(name: str | None, corrections: list[NameCorrection]) -> str | None:
    """The exercise a correction maps `name` to, when `name` is exactly a heard name."""
    if not name:
        return None
    key = " ".join(name.split()).casefold()
    for correction in corrections:
        if correction.heard.casefold() == key:
            return correction.exercise
    return None


def prompt_section(corrections: list[NameCorrection]) -> str:
    """Prompt text telling the model about the user's corrections ("" if none)."""
    if not corrections:
        return ""
    lines = "\n".join(f'        - "{c.heard}" → "{c.exercise}"' for c in corrections)
    return f"""
        IMPORTANT - This user's known Siri mishearings:
        Siri has misheard this user before. Each line maps what Siri transcribed to the exercise the user actually meant:
{lines}
        If the exercise in the input is one of these transcriptions (allowing for plurals, word order, or a small further transcription error), use the exercise it maps to, spelled exactly as shown.
        Names can be in any language or script; compare them as written and do not translate them.
        Do not apply a mapping when the input names a clearly different exercise.
        """
