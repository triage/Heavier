"""Assembles a Year in Review: exact figures from code, two judgements from a model.

`build_review` is the whole pipeline:

1. compute the figures (`year_review_stats`);
2. ask the model to classify the exercises into muscle groups, and compute the
   breakdown from its answers;
3. ask the model, separately, for the persona, given only computed facts
   (favorites, the breakdown, most improved, consistency).

Both model calls are injectable, so the assembly is testable without an API
key. Each can fail on its own: the review still completes, without the slide
that depended on it, because everything else on it is exact and already paid
for, and a lifter would rather see their year than an error.
"""
from __future__ import annotations

import sqlite3
from types import SimpleNamespace
from typing import Any, Callable, Literal

from pydantic import BaseModel, Field

from firebase_functions import logger

from error_logging import log_exception
from llm_agents import lazy_agent, sonnet_model_settings
from model_config import CLAUDE_SONNET_MODEL
from usage_logger import track
from year_review_prompt import (
    CLASSIFY_SYSTEM_PROMPT,
    FALLBACK_MUSCLE_GROUP,
    MAX_PERSONA_DESCRIPTION_CHARS,
    MAX_PERSONA_TITLE_CHARS,
    MUSCLE_GROUPS,
    PERSONA_SYSTEM_PROMPT,
    build_classify_prompt,
    build_persona_prompt,
    exercises_to_classify,
)
from year_review_stats import compute_year_stats, exercise_sets, muscle_group_breakdown

FUNCTION_NAME = "year_review"

# Classification of ~150 exercises at ~15 tokens each, with room to spare.
# Thinking is off (see `sonnet_model_settings`), so this is all output.
MAX_TOKENS_CLASSIFY = 4096
# A title and a sentence or two.
MAX_TOKENS_PERSONA = 512

# Below this share of the year's sets classified by the model, the breakdown is
# mostly the fallback group and says nothing true about the lifter's split, so
# the slide is dropped instead of shown.
MIN_CLASSIFIED_SET_SHARE = 0.5

# Version of the `review` object's shape. The client refuses a version it
# doesn't know rather than rendering a half-understood review.
REVIEW_SCHEMA_VERSION = 1

MuscleGroup = Literal["chest", "back", "shoulders", "arms", "legs", "core", "full_body", "other"]
assert set(MuscleGroup.__args__) == set(MUSCLE_GROUPS)  # type: ignore[attr-defined]


class ExerciseClassification(BaseModel):
    # The exercise's number in the prompt, not its id: see `build_classify_prompt`.
    n: int
    muscleGroup: MuscleGroup


class Classifications(BaseModel):
    """What the classification call returns."""
    classifications: list[ExerciseClassification] = Field(default_factory=list)


class Persona(BaseModel):
    """What the persona call returns."""
    title: str
    description: str


# Built on first call, not at import: the API key secret only resolves inside a
# handler invocation. See `llm_agents.lazy_agent`.
_CLASSIFY_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=Classifications,
    max_tokens=MAX_TOKENS_CLASSIFY,
    system_prompt=CLASSIFY_SYSTEM_PROMPT,
    model_settings=sonnet_model_settings(MAX_TOKENS_CLASSIFY),
)

_PERSONA_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=Persona,
    max_tokens=MAX_TOKENS_PERSONA,
    system_prompt=PERSONA_SYSTEM_PROMPT,
    model_settings=sonnet_model_settings(MAX_TOKENS_PERSONA),
)


def _run(agent, prompt: str) -> tuple[Any, Any]:
    with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL) as t:
        result = agent().run_sync(prompt)
        t.record(result.usage)
    return result.output, result.usage


def classify_with_model(prompt: str) -> tuple[Classifications, Any]:
    """The real classification call. Returns its output and usage."""
    return _run(_CLASSIFY_AGENT, prompt)


def persona_with_model(prompt: str) -> tuple[Persona, Any]:
    """The real persona call. Returns its output and usage."""
    return _run(_PERSONA_AGENT, prompt)


Classify = Callable[[str], tuple[Classifications, Any]]
WritePersona = Callable[[str], tuple[Persona, Any]]


def build_review(
    conn: sqlite3.Connection,
    *,
    year: int,
    through: str,
    units: str,
    language: str = "",
    classify: Classify = classify_with_model,
    write_persona: WritePersona = persona_with_model,
) -> tuple[dict[str, Any], Any]:
    """The finished `review` object for the job document, and the combined
    model usage (None when no model call succeeded).
    """
    stats = compute_year_stats(conn, through)
    if not stats.get("trainingDays"):
        raise ValueError("no lifts in the reviewed year")

    exercises = exercise_sets(conn)
    review: dict[str, Any] = {
        "schemaVersion": REVIEW_SCHEMA_VERSION,
        "year": year,
        "through": through,
        "units": units,
        **stats,
        "muscleGroups": None,
        "persona": None,
    }
    usages = []

    try:
        classifications, usage = classify(build_classify_prompt(exercises))
        usages.append(usage)
        groups = classified_groups(classifications, exercises)
        if classified_set_share(exercises, groups) >= MIN_CLASSIFIED_SET_SHARE:
            review["muscleGroups"] = muscle_group_breakdown(exercises, groups, FALLBACK_MUSCLE_GROUP)
        else:
            logger.warn(
                f"{FUNCTION_NAME}: model classified {len(groups)} of {len(exercises)} exercises; "
                "omitting the muscle group slide"
            )
    except Exception as exc:  # noqa: BLE001 — the figures stand on their own
        log_exception(FUNCTION_NAME, exc, message=f"{FUNCTION_NAME}: classification failed, omitting its slide")

    try:
        # After the classification, so the persona can lean on the real split.
        persona, usage = write_persona(build_persona_prompt(stats, review["muscleGroups"], language))
        usages.append(usage)
        review["persona"] = clean_persona(persona)
    except Exception as exc:  # noqa: BLE001 — as above
        log_exception(FUNCTION_NAME, exc, message=f"{FUNCTION_NAME}: persona failed, omitting its slide")

    return review, combined_usage(usages)


def combined_usage(usages: list[Any]) -> Any:
    """Token totals across the calls that succeeded, in the shape the worker
    reads (`input_tokens`, `output_tokens`); None when none did."""
    usages = [u for u in usages if u is not None]
    if not usages:
        return None
    return SimpleNamespace(
        input_tokens=sum(getattr(u, "input_tokens", 0) or 0 for u in usages),
        output_tokens=sum(getattr(u, "output_tokens", 0) or 0 for u in usages),
    )


def classified_groups(judgement: Classifications, exercises: list[dict[str, Any]]) -> dict[str, str]:
    """Exercise id -> muscle group, from the model's numbered answers.

    A number outside the list is ignored, and a repeated one keeps its first
    answer, so a confused model can't add sets to the breakdown; anything it
    skips falls back to `other` there.
    """
    asked = exercises_to_classify(exercises)
    groups: dict[str, str] = {}
    for c in judgement.classifications:
        if 1 <= c.n <= len(asked):
            groups.setdefault(asked[c.n - 1]["id"], c.muscleGroup)
    return groups


def classified_set_share(exercises: list[dict[str, Any]], groups: dict[str, str]) -> float:
    """The share of the year's sets the model actually classified."""
    total = sum(e["sets"] for e in exercises)
    classified = sum(e["sets"] for e in exercises if e["id"] in groups)
    return classified / total if total else 0.0


def clean_persona(persona: Persona) -> dict[str, str] | None:
    """Trimmed to what the slide can hold; None when there is nothing usable.

    Length is enforced here, not trusted to the prompt: an over-long title
    overflows the slide in a way the user sees immediately.
    """
    title = " ".join(persona.title.split())
    description = " ".join(persona.description.split())
    if not title:
        return None
    return {
        "title": _truncate(title, MAX_PERSONA_TITLE_CHARS),
        "description": _truncate(description, MAX_PERSONA_DESCRIPTION_CHARS),
    }


def _truncate(text: str, limit: int) -> str:
    if len(text) <= limit:
        return text
    cut = text[: limit - 1].rstrip()
    return cut + "…"
