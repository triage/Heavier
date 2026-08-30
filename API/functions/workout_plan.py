from firebase_functions import https_fn, logger

import json

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from workout_plan_core import FUNCTION_NAME, get_workout_plan
from utils import unwrap_protobuf_wrappers
from error_logging import log_exception


def _parse_list_param(raw, name: str) -> list:
    """Parse a parameter that must be a JSON array (list or JSON string)."""
    if isinstance(raw, str):
        try:
            return json.loads(raw)
        except Exception:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message=f"Invalid JSON for '{name}' parameter",
            )
    if isinstance(raw, list):
        return raw
    raise https_fn.HttpsError(
        code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
        message=f"'{name}' must be a JSON array",
    )


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def workout_plan(req: https_fn.CallableRequest) -> list:
    """Generate a workout plan for today.

    See workout_plan_core.get_workout_plan for the response shape; it maps to
    [ExercisePlan] on the iOS side.
    """
    logger.info("workout_plan starting")

    movement_types_raw = req.data.get("movementTypes")
    if not movement_types_raw:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'movementTypes' parameter",
        )

    exercises_raw = req.data.get("exercises")
    if exercises_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'exercises' parameter",
        )

    movement_types = unwrap_protobuf_wrappers(
        _parse_list_param(movement_types_raw, "movementTypes")
    )
    exercises = unwrap_protobuf_wrappers(
        _parse_list_param(exercises_raw, "exercises")
    )

    logger.info(f"movementTypes: {movement_types}")
    logger.info(f"exercises count: {len(exercises)}")

    goal = str(req.data.get("goal", "hypertrophy")).strip()
    preferred_language = str(req.data.get("preferredLanguage", "")).strip() or None

    try:
        result = get_workout_plan(
            movement_types=movement_types,
            exercises=exercises,
            goal=goal,
            preferred_language=preferred_language,
        )
        logger.info(f"workout_plan result count: {len(result)}")
        return result
    except ValueError as e:
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: invalid plan from core")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e),
        )
    except Exception as e:
        log_exception(FUNCTION_NAME, e)
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e),
        )
