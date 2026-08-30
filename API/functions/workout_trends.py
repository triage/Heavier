from firebase_functions import https_fn, logger

import json

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from usage_logger import track
from utils import unwrap_protobuf_wrappers
from error_logging import log_exception
from workout_trends_core import AGENT, CACHE_TTL, FUNCTION_NAME, build_prompt_parts
from model_config import CLAUDE_SONNET_MODEL


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def workout_trends(req: https_fn.CallableRequest) -> str:

    logger.info("workout_trends starting")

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

    # Parse optional trainingSplit param (accept JSON string or list)
    training_split = None
    training_split_raw = req.data.get("trainingSplit")
    if training_split_raw is not None:
        if isinstance(training_split_raw, str):
            try:
                training_split = json.loads(training_split_raw)
            except Exception:
                raise https_fn.HttpsError(
                    code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                    message="Invalid JSON for 'trainingSplit' parameter"
                )
        elif isinstance(training_split_raw, list):
            training_split = training_split_raw
        else:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid 'trainingSplit' parameter type"
            )

    # Parse optional movementTypeRecommendation param (accept JSON string or list)
    movement_type_recommendation = None
    movement_type_recommendation_raw = req.data.get("movementTypeRecommendation")
    if movement_type_recommendation_raw is not None:
        if isinstance(movement_type_recommendation_raw, str):
            try:
                movement_type_recommendation = json.loads(movement_type_recommendation_raw)
            except Exception:
                raise https_fn.HttpsError(
                    code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                    message="Invalid JSON for 'movementTypeRecommendation' parameter"
                )
        elif isinstance(movement_type_recommendation_raw, list):
            movement_type_recommendation = movement_type_recommendation_raw
        else:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid 'movementTypeRecommendation' parameter type"
            )

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # Defensive unwrap for protobuf wrapper types and numeric strings
    processed_lifts = unwrap_protobuf_wrappers(lifts)

    processed_training_split = None
    if training_split is not None:
        processed_training_split = unwrap_protobuf_wrappers(training_split)

    # Optional `userNotes` parameter for additional context
    user_notes = req.data.get("userNotes", "")
    # Sanitize and limit user notes to prevent prompt injection
    if user_notes:
        # Enforce 200 character limit
        user_notes = str(user_notes)[:200]
        # Remove any XML-like tags or special characters that could be used for prompt injection
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    processed_movement_type_recommendation = None
    if movement_type_recommendation is not None:
        processed_movement_type_recommendation = unwrap_protobuf_wrappers(movement_type_recommendation)

    prompt_parts = build_prompt_parts(
        variant="callable",
        lifts=processed_lifts,
        training_split=processed_training_split,
        movement_type_recommendation=processed_movement_type_recommendation,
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
