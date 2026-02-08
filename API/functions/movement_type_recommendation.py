from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re
from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from movement_type_recommendation_core import get_movement_type_recommendation


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def movement_type_recommendation(req: https_fn.CallableRequest) -> list:

    logger.info("movement_type_recommendation starting")

    training_split_raw = req.data.get("trainingSplit")
    if training_split_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'trainingSplit' parameter"
        )

    # Parse trainingSplit param (accept JSON string or list)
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

    # Defensive unwrap for protobuf wrapper types and numeric strings
    training_split = _unwrap_protobuf_wrappers(training_split)
    logger.info(f"processed_training_split: {training_split}")

    # Optional `userNotes` parameter for additional context
    user_notes = req.data.get("userNotes", "")

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    try:
        result = get_movement_type_recommendation(
            training_split=training_split,
            client=client,
            model=CLAUDE_HAIKU_MODEL,
            max_tokens=MAX_TOKENS_DEFAULT,
            user_notes=user_notes,
        )
        return result
    except ValueError as e:
        logger.error(f"Core function error: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )
    except Exception as e:
        logger.error(f"Anthropic call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Anthropic request failed"
        )


_INT_RE = re.compile(r"^-?\d+$")
_FLOAT_RE = re.compile(r"^-?\d+\.\d+$")


def _unwrap_protobuf_wrappers(obj):
    """Defensive unwrap for protobuf wrapper types and numeric strings."""
    if isinstance(obj, dict):
        # unwrap google.protobuf.*Value wrappers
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
