"""Assembles a Year in Review: exact figures from code, two judgements from a model.

`build_review` is the whole pipeline. It computes the figures
(`year_review_stats`), asks the model to classify exercises and write the
persona, and merges the two. The model is injectable so the assembly is
testable without an API key.

If the model call fails the review still completes, without the two slides that
depend on it: everything else on the review is exact and already paid for, and
a lifter would rather see their year than an error.
"""
from __future__ import annotations

import sqlite3
from typing import Any, Callable, Literal

from pydantic import BaseModel, Field

from error_logging import log_exception
from llm_agents import lazy_agent, sonnet_model_settings
from model_config import CLAUDE_SONNET_MODEL
from usage_logger import track
from year_review_prompt import (
    FALLBACK_MUSCLE_GROUP,
    MAX_PERSONA_DESCRIPTION_CHARS,
    MAX_PERSONA_TITLE_CHARS,
    MUSCLE_GROUPS,
    SYSTEM_PROMPT,
    build_user_prompt,
)
from year_review_stats import compute_year_stats, exercise_sets, muscle_group_breakdown

FUNCTION_NAME = "year_review"

# Classification of ~150 exercises at ~25 tokens each plus the persona, with room
# to spare. Thinking is off (see `sonnet_model_settings`), so this is all output.
MAX_TOKENS_YEAR_REVIEW = 6144

# Version of the `review` object's shape. The client refuses a version it
# doesn't know rather than rendering a half-understood review.
REVIEW_SCHEMA_VERSION = 1

MuscleGroup = Literal["chest", "back", "shoulders", "arms", "legs", "core", "full_body", "other"]
assert set(MuscleGroup.__args__) == set(MUSCLE_GROUPS)  # type: ignore[attr-defined]


class ExerciseClassification(BaseModel):
    id: str
    muscleGroup: MuscleGroup


class Persona(BaseModel):
    title: str
    description: str


class YearReviewJudgement(BaseModel):
    """What the model returns. Everything else on the review is computed."""
    classifications: list[ExerciseClassification] = Field(default_factory=list)
    persona: Persona


# Built on first call, not at import: the API key secret only resolves inside a
# handler invocation. See `llm_agents.lazy_agent`.
_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=YearReviewJudgement,
    max_tokens=MAX_TOKENS_YEAR_REVIEW,
    system_prompt=SYSTEM_PROMPT,
    model_settings=sonnet_model_settings(MAX_TOKENS_YEAR_REVIEW),
)


def judge_with_model(prompt: str) -> tuple[YearReviewJudgement, Any]:
    """The real model call. Returns the judgement and its usage."""
    with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage)
    usage = result.usage() if callable(result.usage) else result.usage
    return result.output, usage


Judge = Callable[[str], tuple[YearReviewJudgement, Any]]


def build_review(
    conn: sqlite3.Connection,
    *,
    year: int,
    through: str,
    units: str,
    language: str = "",
    judge: Judge = judge_with_model,
) -> tuple[dict[str, Any], Any]:
    """The finished `review` object for the job document, and the model usage
    (None when the model was not called or failed).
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

    try:
        judgement, usage = judge(build_user_prompt(stats, exercises, language))
    except Exception as exc:  # noqa: BLE001 — the figures stand on their own
        log_exception(FUNCTION_NAME, exc, message=f"{FUNCTION_NAME}: model call failed, omitting its slides")
        return review, None

    review["muscleGroups"] = muscle_group_breakdown(
        exercises, classified_groups(judgement, exercises), FALLBACK_MUSCLE_GROUP
    )
    review["persona"] = clean_persona(judgement.persona)
    return review, usage


def classified_groups(judgement: YearReviewJudgement, exercises: list[dict[str, Any]]) -> dict[str, str]:
    """Exercise id -> muscle group, keeping only ids that were actually asked about.

    A model that invents or garbles an id must not be able to add sets to the
    breakdown; anything it skips falls back to `other` in the breakdown.
    """
    known = {e["id"] for e in exercises}
    return {c.id: c.muscleGroup for c in judgement.classifications if c.id in known}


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
