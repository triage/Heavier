from firebase_functions import https_fn

from error_logging import log_exception
from vocabulary import exercise_resolve_name_with_source, vocabulary_get_exercises

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from lift_resolve_params_core import resolve_lift_params
from name_corrections import correction_for, parse_name_corrections
from siri_pool import language_key
from warmup import is_warmup_request, warmup_response
from siri_pool_serving import (
    POOLED_CORRECTION_SOURCE,
    SUPPRESSED_FIELD,
    client_supports_pooled,
    parse_suppressed,
    pooled_match,
    prefetch,
    prefetch_in_background,
)

FUNCTION_NAME = "lift_resolve_params"

# nameSource for a name taken from the user's learned Siri corrections. The
# client treats it like an exact match: the user recorded that exercise after
# this exact mishearing before.
USER_CORRECTION_SOURCE = "user_correction"


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def lift_resolve_params(req: https_fn.CallableRequest) -> dict:
    """Parse voice input into structured lift parameters and resolve the exercise name."""

    # The app warms this function before Siri needs it (see `warmup`).
    if is_warmup_request(req.data):
        _warm_caches(req.data)
        return warmup_response()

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
    if supports_pooled:
        # Load the pool flag and trusted pairs while the model parses the
        # input, so `pooled_match` below finds them cached.
        prefetch_in_background(lang)

    try:
        parsed = resolve_lift_params(
            query=query,
            recent_exercises=recent_exercises,
            name_corrections=name_corrections,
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
        if not corrected and supports_pooled:
            pooled = pooled_match(
                exercise_name,
                lang=lang,
                recent_exercises=recent_exercises,
                personal=name_corrections,
                suppressed=pooled_suppressed,
            )
        if pooled:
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


def _warm_caches(data: dict) -> None:
    """Fill the caches a Siri request reads, so the first one after a warm-up doesn't wait on them.

    The ping's caller isn't waiting on it, so loading here costs the user
    nothing. Never raises: a warm-up must always succeed.
    """
    prefetch(language_key(data.get("preferredLanguage")))
    try:
        vocabulary_get_exercises()
    except Exception as e:  # noqa: BLE001 — the Siri request reads it itself if this failed
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: warming the vocabulary failed",
                      severity="WARNING")
