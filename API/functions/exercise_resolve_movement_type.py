import json
from enum import Enum
from typing import Literal
from pydantic import BaseModel, Field
from pydantic_ai import UseEnumMemberDocstrings
from firebase_functions import https_fn

import jev_client
from error_logging import log_exception
from feature_flags import use_jev
from shared_params import (
    ANTHROPIC_API_KEY,
    LOGFIRE_TOKEN,
    TYPESAFE_API_KEY,
    FUNCTION_MEMORY,
    FUNCTION_CONCURRENCY,
)
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from llm_agents import lazy_agent
from usage_logger import track
from utils import response_language_name

FUNCTION_NAME = "exercise_resolve_movement_type"


class Constants:
    # Below this Choice confidence the answer is reported as "unknown" rather
    # than trusted. "unknown" is already a first-class answer the app handles,
    # so a hedge costs little while a wrong bucket skews workout recommendations.
    # Starting point — tune against the integration cases.
    MIN_CONFIDENCE = 0.5


UNKNOWN_MOVEMENT_TYPE = "unknown"

class JevMovementType(UseEnumMemberDocstrings, str, Enum):
    """Movement type buckets as Jev sees them.

    Each member's docstring is its description in the schema, which Jev reads
    as that option's criteria. They carry what the Claude prompt's few-shot
    examples taught, so both paths bucket the same exercises the same way.
    """

    push = "push"
    """Upper-body pressing: pushing weight away from the body, e.g. bench press, overhead press, push-up, dip, tricep extension."""
    pull = "pull"
    """Upper-body pulling: pulling weight toward the body, e.g. lat pull-down, row, pull-up, bicep curl, rear delt fly."""
    legs = "legs"
    """Lower body, including hip hinges: e.g. squat, deadlift, leg press, lunge, leg curl, calf raise."""
    core = "core"
    """Trunk and abdominal work: e.g. ab crunch, plank, Russian twist, hanging leg raise."""
    unknown = UNKNOWN_MOVEMENT_TYPE
    """Not a recognisable strength exercise, or too ambiguous to place in any bucket above."""


class JevMovementTypeClassification(BaseModel):
    """Classifies a weightlifting exercise name into a movement type bucket."""

    # Member values are fixed English keywords, so the answer is language-
    # independent by construction — no instruction needed for non-English input.
    movement_type: JevMovementType = Field(
        description=(
            "Which movement type bucket does this weightlifting exercise belong to? "
            "The exercise name may be in a language other than English."
        ),
    )


class MovementTypeClassification(BaseModel):
    """Maps an exercise name to a movement type bucket."""
    movement_type: Literal["push", "pull", "legs", "core", "unknown"] = "unknown"


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=MovementTypeClassification,
    max_tokens=MAX_TOKENS_DEFAULT,
)

_JEV_AGENT = jev_client.lazy_jev_agent(name=FUNCTION_NAME, output_type=JevMovementTypeClassification)


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN, TYPESAFE_API_KEY],
)
def exercise_resolve_movement_type(req: https_fn.CallableRequest) -> dict:
    """Take the text parameter passed to this HTTP endpoint and insert it into
    a new document in the 'messages' collection."""
    # Grab the text parameter.
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No text parameter provided"
        )

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    return resolve_movement_type(query, preferred_language)


def resolve_movement_type(query: str, preferred_language: str = "") -> dict:
    """Classify `query` via Jev when the `jev` flag is on, else (or on any Jev
    failure) via Claude. Returns the `{"movement_type": ...}` wire shape."""
    if use_jev():
        try:
            return {"movement_type": _resolve_with_jev(query)}
        except Exception as e:  # noqa: BLE001 — any Jev failure falls back to Claude
            log_exception(
                FUNCTION_NAME,
                e,
                message=f"{FUNCTION_NAME}: Jev failed; falling back to Claude",
                severity="WARNING",
            )

    return _resolve_with_claude(query, preferred_language)


def _resolve_with_jev(query: str) -> str:
    """Classify `query` with a single Jev pick-one question.

    The name goes to Jev labelled as `exercise_name` rather than bare: a bare
    non-English name ("Kreuzheben") drops Jev's confidence below
    `Constants.MIN_CONFIDENCE` even when it picks the right bucket.
    """
    prompt = json.dumps({"exercise_name": query}, ensure_ascii=False)
    result = jev_client.run(FUNCTION_NAME, _JEV_AGENT(), prompt)
    if jev_client.confidence(result, "movement_type") < Constants.MIN_CONFIDENCE:
        return UNKNOWN_MOVEMENT_TYPE
    return result.output.movement_type.value


def _resolve_with_claude(query: str, preferred_language: str) -> dict:
    """The original Haiku classification path."""
    # Add language instruction if preferred language is specified
    language_instruction = ""
    if response_language_name(preferred_language):
        language_instruction = f"""
        NOTE: Return the JSON in English regardless of language preference.
        The movement_type values must always be: "push", "pull", "legs", "core", or "unknown" (English keywords)
        """

    prompt = f"""
        Weightlifting
        Analyze the exercise type and respond in JSON: {{ movement_type }}
        Possible values are "push" "pull" "legs" "core" or "unknown" 
        {language_instruction}
        ---
        Example: "deadlift"
        Result: {{ movement_type: "legs" }}
        ---
        Example: "bench press"
        Result: {{ movement_type: "push" }}
        ---
        Example: "lat pull-down"
        Result: {{ movement_type: "pull" }}
        ---
        Example: "ab crunch"
        Result: {{ movement_type: "core" }}
        =====
        {query}
        """

    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage)

    return result.output.model_dump()
