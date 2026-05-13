from anthropic import Anthropic
from firebase_functions import https_fn

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from speech_parse_lifts_core import parse_speech_lifts


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def speech_parse_lifts(req: https_fn.CallableRequest) -> list[dict]:
    """Parse a spoken workout description into an array of {sets, reps, weight} entries."""

    transcription = req.data.get("transcription")
    if not transcription:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No transcription provided"
        )

    units = req.data.get("units", "lbs")

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    try:
        result = parse_speech_lifts(
            transcription=transcription,
            client=client,
            model=CLAUDE_HAIKU_MODEL,
            max_tokens=MAX_TOKENS_DEFAULT,
            units=units,
        )
    except ValueError as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )

    if result.get("inputUnclear"):
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="We couldn't understand your recording. Please try again."
        )

    lifts = result.get("lifts", [])
    if not lifts:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No lifts found in your recording. Please try again."
        )

    return lifts
