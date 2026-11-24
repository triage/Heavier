from firebase_functions import https_fn

from vocabulary import exercise_resolve_name_with_source

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from lift_resolve_params_core import parse_recently_viewed, resolve_lift_params
from name_corrections import correction_for, parse_name_corrections
from siri_pool import language_key
from siri_pool_serving import POOLED_CORRECTION_SOURCE, SUPPRESSED_FIELD, client_supports_pooled, parse_suppressed, pooled_match

# nameSource for a name taken from the user's learned Siri corrections. The
# client treats it like an exact match: the user recorded that exercise after
# this exact mishearing before.
USER_CORRECTION_SOURCE = "user_correction"

# nameSource for a name that is the exercise the user had open in the app just
# before asking Siri. It's one of the user's own exercises, so the client treats
# it like an exact match and the vocabulary never snaps it to another name.
RECENTLY_VIEWED_SOURCE = "recently_viewed"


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
    # Optional: the user's learned Siri mishearings, `[{heard, exercise}]`.
    name_corrections = parse_name_corrections(req.data.get("name_corrections"))
    # Optional: pooled heard names this user rejected before, and the app's language.
    pooled_suppressed = parse_suppressed(req.data.get(SUPPRESSED_FIELD))
    supports_pooled = client_supports_pooled(req.data)
    lang = language_key(req.data.get("preferredLanguage"))
    # Optional: the exercise the user opened in the app moments before asking.
    recently_viewed = parse_recently_viewed(req.data.get("recently_viewed_exercise"))

    try:
        parsed = resolve_lift_params(
            query=query,
            recent_exercises=recent_exercises,
            name_corrections=name_corrections,
            recently_viewed_exercise=recently_viewed,
        )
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
    pooled = None
    if exercise_name:
        recent_lower = {r.lower() for r in recent_exercises}
        corrected = correction_for(exercise_name, name_corrections)
        correction_targets = {c.exercise.casefold() for c in name_corrections}
        is_recently_viewed = (
            recently_viewed is not None
            and exercise_name.casefold() == recently_viewed.casefold()
        )
        if not corrected and not is_recently_viewed and supports_pooled:
            pooled = pooled_match(
                exercise_name,
                lang=lang,
                recent_exercises=recent_exercises,
                personal=name_corrections,
                suppressed=pooled_suppressed,
            )
        if is_recently_viewed:
            # The user was just looking at this exact exercise, a fresher signal
            # than any learned mishearing of the same words.
            exercise_name = recently_viewed
            name_source = RECENTLY_VIEWED_SOURCE
        elif pooled:
            # Other users taught this mishearing and the owner approved it.
            exercise_name = pooled.exercise
            name_source = POOLED_CORRECTION_SOURCE
        elif corrected:
            # The model kept the misheard name; apply the user's correction.
            exercise_name = corrected
            name_source = USER_CORRECTION_SOURCE
        elif exercise_name.casefold() in correction_targets:
            # The model already applied a correction. The target is one of the
            # user's own exercises, so don't let the vocabulary snap it away.
            name_source = USER_CORRECTION_SOURCE
        elif exercise_name.lower() in recent_lower:
            name_source = "exact_recent"
        else:
            resolved, source = exercise_resolve_name_with_source(exercise_name)
            if resolved:
                exercise_name = resolved
                name_source = source
            else:
                name_source = "unresolved"

    response = {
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
    if pooled:
        response["pooledCorrection"] = {"heard": pooled.heard, "exercise": pooled.exercise}
    return response
