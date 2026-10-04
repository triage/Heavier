from firebase_functions import https_fn

from vocabulary import exercise_resolve_name_with_source

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from lift_resolve_params_core import resolve_lift_params


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def lift_resolve_params(req: https_fn.CallableRequest) -> dict:
    """Parse voice input into structured lift parameters and resolve the exercise name."""

    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No text parameter provided"
        )

    recent_exercises = req.data.get("recent_exercises", [])

    try:
        parsed = resolve_lift_params(query=query, recent_exercises=recent_exercises)
    except Exception as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )

    exercise_name = parsed.exercise

    # Resolve the exercise name. We always preserve the raw extraction in
    # name_original so the client can fall back to it (e.g. when offering to
    # create a new exercise) instead of using a possibly-wrong vocab snap.
    exercise_name_original = exercise_name
    name_source: str | None = None
    if exercise_name:
        recent_lower = {r.lower() for r in recent_exercises}
        if exercise_name.lower() in recent_lower:
            name_source = "exact_recent"
        else:
            resolved, source = exercise_resolve_name_with_source(exercise_name)
            if resolved:
                exercise_name = resolved
                name_source = source
            else:
                name_source = "unresolved"

    return {
        "name": exercise_name,
        "name_original": exercise_name_original,
        "nameSource": name_source,
        "weight": parsed.weight,
        # Only meaningful alongside a weight; the client uses the user's unit
        # setting when this is null.
        "weightUnits": parsed.weightUnits if parsed.weight is not None else None,
        "sets": parsed.sets,
        "reps": parsed.reps,
        "isBodyweight": parsed.isBodyweight,
        "inputUnclear": parsed.inputUnclear,
    }
