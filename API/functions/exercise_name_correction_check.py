from firebase_functions import https_fn

from exercise_name_correction_check_core import RequestError, judge_attempts, parse_request
from shared_params import (
    ANTHROPIC_API_KEY,
    LOGFIRE_TOKEN,
    TYPESAFE_API_KEY,
    FUNCTION_MEMORY,
    FUNCTION_CONCURRENCY,
)


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN, TYPESAFE_API_KEY],
)
def exercise_name_correction_check(req: https_fn.CallableRequest) -> dict:
    """Judge which failed Siri attempts were mishearings of the recorded exercise.

    Parameters:
        exercise_name: The exercise the user just recorded a lift for.
        attempts: Up to 5 failed attempts from the previous 5 minutes, each
            `{heard_name, lift_count, seconds_before}`.

    Returns:
        `{"corrections": [{"heard_name", "is_mishearing"}, ...]}`, one entry
        per attempt in request order. Nothing is stored server-side; the app
        keeps the corrections judged true.
    """
    try:
        exercise_name, attempts = parse_request(req.data)
    except RequestError as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message=str(e),
        )

    try:
        judgements = judge_attempts(exercise_name, attempts)
    except Exception as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e),
        )

    return {"corrections": [j.model_dump() for j in judgements]}
