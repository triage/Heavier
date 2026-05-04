from anthropic import Anthropic
from firebase_functions import https_fn

from vocabulary import exercise_resolve_name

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

    # Get optional database matches for the voice input query
    possible_matches = req.data.get("possible_matches", [])

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    try:
        result = resolve_lift_params(
            query=query,
            client=client,
            model=CLAUDE_HAIKU_MODEL,
            max_tokens=MAX_TOKENS_DEFAULT,
            recent_exercises=recent_exercises,
            possible_matches=possible_matches,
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

    # Resolve the exercise name
    exercise_name_original = exercise_name
    if exercise_name:
        # Skip resolution if LLM already matched to a recent exercise (exact match)
        if exercise_name in recent_exercises:
            # LLM found exact match in recent exercises, use it as-is
            pass
        else:
            # Resolve against full vocabulary
            exercise_name = exercise_resolve_name(exercise_name) or exercise_name

    # return the json response of the exercise name, weight, sets, and reps
    return {
        "name": exercise_name,
        "name_original": exercise_name_original,
        "weight": weight,
        "sets": sets,
        "reps": reps,
        "isBodyweight": is_bodyweight,
        "inputUnclear": input_unclear,
    }
