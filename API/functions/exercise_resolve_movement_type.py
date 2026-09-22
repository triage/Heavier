from typing import Literal
from pydantic import BaseModel
from firebase_functions import https_fn
from typesafe_sdk import Choice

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

# Jev Choice criteria. The descriptions carry what the Claude prompt's few-shot
# examples taught, so both paths bucket the same exercises the same way.
_MOVEMENT_TYPE_CRITERIA = {
    "push": "Upper-body pressing: pushing weight away from the body, e.g. bench press, overhead press, push-up, dip, tricep extension.",
    "pull": "Upper-body pulling: pulling weight toward the body, e.g. lat pull-down, row, pull-up, bicep curl, rear delt fly.",
    "legs": "Lower body, including hip hinges: e.g. squat, deadlift, leg press, lunge, leg curl, calf raise.",
    "core": "Trunk and abdominal work: e.g. ab crunch, plank, Russian twist, hanging leg raise.",
    UNKNOWN_MOVEMENT_TYPE: "Not a recognisable strength exercise, or too ambiguous to place in any bucket above.",
}


class MovementTypeClassification(BaseModel):
    """Maps an exercise name to a movement type bucket."""
    movement_type: Literal["push", "pull", "legs", "core", "unknown"] = "unknown"


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=MovementTypeClassification,
    max_tokens=MAX_TOKENS_DEFAULT,
)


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
    """Classify `query` with a single Jev Choice question.

    Criteria keys are fixed English keywords, so the answer is language-
    independent by construction — no instruction needed for non-English input.
    """
    response = jev_client.ask(
        FUNCTION_NAME,
        state={"exercise_name": query},
        questions={
            "movement_type": Choice(
                instructions=(
                    "`exercise_name` is a weightlifting exercise, possibly in a language other "
                    "than English. Which movement type bucket does it belong to?"
                ),
                criteria=_MOVEMENT_TYPE_CRITERIA,
            ),
        },
    )
    answer = response.choices["movement_type"]
    if answer.confidence < Constants.MIN_CONFIDENCE:
        return UNKNOWN_MOVEMENT_TYPE
    return answer.choice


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
