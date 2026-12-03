from firebase_functions import https_fn
from error_logging import log_exception
from shared_params import FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from vocabulary import vocabulary_add_exercise

FUNCTION_NAME = "exercise_add_name"


@https_fn.on_call(memory=FUNCTION_MEMORY, concurrency=FUNCTION_CONCURRENCY)
def exercise_add_name(req: https_fn.CallableRequest) -> dict:
    """Add an exercise name to the shared vocabulary.

    A callable must return JSON-serializable data or raise `HttpsError`.
    Returning an `https_fn.Response` (as this function used to) makes the
    callable layer fail with "Object of type Response is not JSON serializable",
    so every call answered HTTP 500, even after the name had been saved.

    Request:
        query: The exercise name, as the user said or typed it (any language).

    Returns:
        `{"ok": True}` once the name is in the vocabulary.
    """
    query = req.data.get("query") if isinstance(req.data, dict) else None
    if not isinstance(query, str) or not query.strip():
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No query parameter provided",
        )
    try:
        vocabulary_add_exercise(query)
    except Exception as e:
        log_exception(FUNCTION_NAME, e)
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Could not add the exercise name",
        )

    return {"ok": True}
