from firebase_functions import https_fn, logger

import json
from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, TYPESAFE_API_KEY, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from movement_type_recommendation_core import FUNCTION_NAME, get_movement_type_recommendation
from utils import unwrap_protobuf_wrappers
from error_logging import log_exception


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN, TYPESAFE_API_KEY],
)
def movement_type_recommendation(req: https_fn.CallableRequest) -> list:

    logger.info("movement_type_recommendation starting")

    training_split_raw = req.data.get("trainingSplit")
    if training_split_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'trainingSplit' parameter"
        )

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

    training_split = unwrap_protobuf_wrappers(training_split)
    logger.info(f"processed_training_split: {training_split}")

    user_notes = req.data.get("userNotes", "")

    try:
        return get_movement_type_recommendation(
            training_split=training_split,
            user_notes=user_notes,
        )
    except Exception as e:
        log_exception(FUNCTION_NAME, e)
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )
