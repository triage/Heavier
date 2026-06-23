from anthropic import Anthropic
from firebase_functions import https_fn

from vocabulary import exercise_resolve_name_with_source

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from lift_resolve_params_core import resolve_lift_params

@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def lift_resolve_params(req: https_fn.CallableRequest) -> dict[str, str | None]:
    """Parse voice input into structured lift parameters and resolve the exercise name."""

    # Grab the text parameter.
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No text parameter provided"
        )

    # Get optional recent exercises for better name recognition
    recent_exercises = req.data.get("recent_exercises", [])

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    try:
        result = resolve_lift_params(
            query=query,
            client=client,
            model=CLAUDE_HAIKU_MODEL,
            max_tokens=MAX_TOKENS_DEFAULT,
            recent_exercises=recent_exercises,
        )
    except ValueError as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )

    exercise_name: str | None = result.get("exercise")
    weight = result.get("weight")
    sets = result.get("sets")
    reps = result.get("reps")
    is_bodyweight: bool = result.get("isBodyweight", False)
    input_unclear: bool = result.get("inputUnclear", False)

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

    # return the json response of the exercise name, weight, sets, and reps
    return {
        "name": exercise_name,
        "name_original": exercise_name_original,
        "nameSource": name_source,
        "weight": weight,
        "sets": sets,
        "reps": reps,
        "isBodyweight": is_bodyweight,
        "inputUnclear": input_unclear,
    }
