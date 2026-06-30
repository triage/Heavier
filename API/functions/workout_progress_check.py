from firebase_functions import https_fn, logger

import json

from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from shared_params import ANTHROPIC_API_KEY
from llm_agents import lazy_agent
from usage_logger import track
from utils import unwrap_protobuf_wrappers

FUNCTION_NAME = "workout_progress_check"


_SYSTEM_PROMPT = """\
You are a brief, practical weightlifting coach giving a quick mid-workout
check-in. The user is still at the gym and wants a fast status update; this
is a progressive overload weightlifting app.

You will receive a JSON array of lifts logged so far today. Each lift includes
the exercise name and optionally a movementType (push, pull, legs, core, etc.).

Your task: give an extremely brief check-in — 5 sentences maximum — that
covers:
1. Identify the workout focus from the movement types present (e.g. push day,
   pull day, leg day, core work, or a combination).
2. How well the user has covered the muscles within that focus so far.
3. One concrete suggestion for what to add before finishing, based on their
   current workout focus — do not suggest switching to a different movement
   type.

Guidelines:
- Plain conversational text only — no markdown, no bullet points, no
  asterisks, no bold.
- 5 sentences maximum — be direct and concise.
- Speak like a coach giving a quick heads-up between sets.
- Respect the user's intended workout split — if they are doing push
  exercises, do not flag missing pull or leg work.
- Base your analysis on exercise names and movementType when provided.
- If the workout looks complete for its focus, say so briefly and encourage
  them to wrap up.
- Do not recap every individual exercise — focus on the overall picture.
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=str,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_DEFAULT,
)


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def workout_progress_check(req: https_fn.CallableRequest) -> str:
    """Brief mid-workout check-in (5 sentences max) suitable for Siri to read."""

    logger.info("workout_progress_check starting")

    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )

    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid JSON for 'lifts' parameter"
            )
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Invalid 'lifts' parameter type"
        )

    if len(lifts) == 0:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No lifts provided for progress check"
        )

    processed_lifts = unwrap_protobuf_wrappers(lifts)
    processed_lifts = sorted(processed_lifts, key=lambda lift: lift.get("timestamp", ""))
    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False, indent=2)

    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = (
            f"\nIMPORTANT: Respond in {preferred_language}. "
            f"Write the entire response in {preferred_language}, not English.\n"
        )

    user_prompt = f"""\
{language_instruction}
Lifts logged so far today:
{lifts_for_prompt}
"""

    try:
        with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
            result = _AGENT().run_sync(user_prompt)
            t.record(result.usage())
    except Exception as e:
        logger.error(f"workout_progress_check LLM call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Anthropic request failed"
        )

    cleaned = (result.output or "").strip()
    if not cleaned:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )

    return cleaned
