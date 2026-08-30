from firebase_functions import https_fn, logger

import json

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from usage_logger import track
from utils import unwrap_protobuf_wrappers
from error_logging import log_exception
from workout_summary_core import AGENT, CACHE_TTL, FUNCTION_NAME, build_prompt_parts
from model_config import CLAUDE_SONNET_MODEL


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def workout_summary(req: https_fn.CallableRequest) -> str:
    """
    Generate a supportive daily workout summary based on today's lifts.

    Parameters:
        lifts: Array of lift objects from today's workout
        exerciseHistory: Optional dict mapping exercise names to their historical lifts (last 3 weeks)
        userNotes: Optional user context/notes

    Returns:
        Markdown-formatted workout summary from a supportive but honest coach
    """

    logger.info("workout_summary starting")

    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )

    # Parse lifts param (accept JSON string or list)
    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid JSON for 'lifts' parameter"
            )
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Invalid 'lifts' parameter type"
        )

    if len(lifts) == 0:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No lifts provided for summary"
        )

    # Parse optional exerciseHistory param
    exercise_history_raw = req.data.get("exerciseHistory")
    exercise_history = None
    if exercise_history_raw is not None:
        if isinstance(exercise_history_raw, str):
            try:
                exercise_history = json.loads(exercise_history_raw)
            except Exception:
                raise https_fn.HttpsError(
                    code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                    message="Invalid JSON for 'exerciseHistory' parameter"
                )
        elif isinstance(exercise_history_raw, dict):
            exercise_history = exercise_history_raw
        else:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid 'exerciseHistory' parameter type"
            )

    # Defensive unwrap for protobuf wrapper types and numeric strings
    processed_lifts = unwrap_protobuf_wrappers(lifts)

    # Sort lifts in ascending chronological order so the LLM sees the workout
    # progression from earliest to latest (e.g. warm-up → working sets with
    # increasing weight).  The client may send them in any order, so we
    # normalise here.
    processed_lifts = sorted(
        processed_lifts,
        key=lambda lift: lift.get("timestamp", ""),
    )

    # Process exercise history if provided
    processed_history = None
    if exercise_history is not None:
        processed_history = unwrap_protobuf_wrappers(exercise_history)

        # Sort each exercise's historical lifts ascending by timestamp so the
        # LLM reads the progression from oldest → newest and can correctly
        # identify improvements in weight/reps over time.
        for exercise_name in processed_history:
            processed_history[exercise_name] = sorted(
                processed_history[exercise_name],
                key=lambda lift: lift.get("timestamp", ""),
            )

    # Optional `userNotes` parameter for additional context
    user_notes = req.data.get("userNotes", "")
    # Sanitize and limit user notes to prevent prompt injection
    if user_notes:
        # Enforce 200 character limit
        user_notes = str(user_notes)[:200]
        # Remove any XML-like tags or special characters that could be used for prompt injection
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    prompt_parts = build_prompt_parts(
        lifts=processed_lifts,
        exercise_history=processed_history,
        user_notes=user_notes,
        preferred_language=preferred_language,
    )

    try:
        with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL, cache_ttl=CACHE_TTL) as t:
            result = AGENT().run_sync(prompt_parts)
            t.record(result.usage)
    except Exception as e:
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: Anthropic call failed")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Anthropic request failed"
        )

    cleaned = (result.output or "").strip()
    if not cleaned:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )

    return cleaned
