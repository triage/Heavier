from firebase_functions import https_fn

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from speech_parse_lifts_core import parse_speech_lifts


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def speech_parse_lifts(req: https_fn.CallableRequest) -> list[dict]:
    """Parse a spoken workout description into an array of {sets, reps, weight} entries."""

    transcription = req.data.get("transcription")
    if not transcription:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No transcription provided"
        )

    units = req.data.get("units", "lbs")

    try:
        parsed = parse_speech_lifts(transcription=transcription, units=units)
    except Exception as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )

    if parsed.inputUnclear:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="We couldn't understand your recording. Please try again."
        )

    if not parsed.lifts:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No lifts found in your recording. Please try again."
        )

    return [lift.model_dump() for lift in parsed.lifts]
