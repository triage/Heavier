from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from workout_plan_core import get_workout_plan


_INT_RE = re.compile(r"^-?\d+$")
_FLOAT_RE = re.compile(r"^-?\d+\.\d+$")


def _unwrap_protobuf_wrappers(obj):
    """Recursively unwrap protobuf wrapper types and coerce numeric strings."""
    if isinstance(obj, dict):
        if "@type" in obj and "value" in obj:
            return _unwrap_protobuf_wrappers(obj["value"])
        return {k: _unwrap_protobuf_wrappers(v) for k, v in obj.items()}
    if isinstance(obj, list):
        return [_unwrap_protobuf_wrappers(v) for v in obj]
    if isinstance(obj, str):
        s = obj.strip()
        if _INT_RE.match(s):
            try:
                return int(s)
            except Exception:
                return obj
        if _FLOAT_RE.match(s):
            try:
                return float(s)
            except Exception:
                return obj
        return obj
    return obj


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


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def workout_plan(req: https_fn.CallableRequest) -> list:
    """
    Generate a workout plan for today.

    Request parameters
    ------------------
    movementTypes : list[str]  (required)
        Movement types to program, e.g. ["push", "legs"].
        Typically the output of the movement_type_recommendation function.

    exercises : list[dict]  (required)
        Exercises filtered to the requested movement types with recent lift
        history. Each item:
        {
            "name": str,
            "movementType": str,
            "recentLifts": [
                {
                    "date": "YYYY-MM-DD",
                    "lifts": [{ "weight": float, "reps": int, "sets": int }]
                }
            ]
        }
        recentLifts should be sorted most-recent first and capped at ~10
        sessions to keep prompt size reasonable.

    goal : str  (optional, default "hypertrophy")
        "hypertrophy" | "strength" | "endurance"

    preferredLanguage : str  (optional)
        BCP-47 language tag. When provided and not English, the 'reason'
        field in each recommended lift is written in that language.

    Response
    --------
    list[dict] — maps to [ExercisePlan] in the iOS app. Each item:
    {
        "exerciseName": str,
        "movementType": str,
        "recommendedLift": {
            "weight": float,
            "reps": int,
            "sets": int,
            "change": str,   // weight_increase | weight_decrease |
                             // reps_increase | maintain | new_exercise
            "reason": str
        }
    }
    """
    logger.info("workout_plan starting")

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    # --- required params ---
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

    movement_types = _unwrap_protobuf_wrappers(
        _parse_list_param(movement_types_raw, "movementTypes")
    )
    exercises = _unwrap_protobuf_wrappers(
        _parse_list_param(exercises_raw, "exercises")
    )

    logger.info(f"movementTypes: {movement_types}")
    logger.info(f"exercises count: {len(exercises)}")

    # --- optional params ---
    goal = str(req.data.get("goal", "hypertrophy")).strip()
    preferred_language = str(req.data.get("preferredLanguage", "")).strip() or None

    try:
        result = get_workout_plan(
            movement_types=movement_types,
            exercises=exercises,
            goal=goal,
            client=client,
            model=CLAUDE_SONNET_MODEL,
            max_tokens=MAX_TOKENS_LONG_RESPONSE,
            preferred_language=preferred_language,
        )
        logger.info(f"workout_plan result count: {len(result)}")
        return result
    except ValueError as e:
        logger.error(f"Core function error: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e),
        )
    except Exception as e:
        logger.error(f"Anthropic call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Anthropic request failed",
        )
