"""Firebase callable wrapper for the daily goal recommender.

Request parsing, protobuf unwrapping, and error mapping live here; the prompt
and the model call live in `exercise_goal_core` so they can be tested directly.
"""
from firebase_functions import https_fn, logger

import json

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN
from exercise_goal_core import DEFAULT_GOAL, get_exercise_goal
from utils import unwrap_protobuf_wrappers


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN])
def exercise_goal(req: https_fn.CallableRequest) -> dict:
    """Recommend today's sets, reps, and weight for one exercise.

    Returns fields: weight, reps, sets, change, reason
    """

    logger.info("starting")

    # Require the `lifts` parameter (must not be None)
    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )

    # Optional `goal` parameter (hypertrophy, strength, or endurance)
    goal = req.data.get("goal", DEFAULT_GOAL)

    lifts = None
    # If the client sends a JSON string, parse it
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

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    processed_lifts = unwrap_protobuf_wrappers(lifts)

    try:
        result = get_exercise_goal(
            lifts=processed_lifts,
            goal=goal,
            preferred_language=preferred_language,
        )
    except Exception as e:
        logger.error(f"exercise_goal LLM call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )

    return result.model_dump()
