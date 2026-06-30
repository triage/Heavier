from firebase_functions import https_fn, logger

import json

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from llm_agents import lazy_agent
from usage_logger import track
from utils import unwrap_protobuf_wrappers

FUNCTION_NAME = "workout_summary"


_SYSTEM_PROMPT = """\
You are a supportive weightlifting coach providing a brief, encouraging daily
workout summary. This is a progressive overload weightlifting app — the user's
primary goal is to get stronger over time by gradually increasing weight, reps,
or sets.

You will receive a JSON array of lifts from today's session, e.g.:
[
  { "timestamp": "2025-12-25T14:30:00", "exercise": "Bench Press", "weight": 185, "sets": 3, "reps": 8, "units": "lbs" },
  { "timestamp": "2025-12-25T14:45:00", "exercise": "Incline Dumbbell Press", "weight": 60, "sets": 3, "reps": 10, "units": "lbs" }
]

You may also receive recent history (last 3 weeks) for each exercise performed,
with a "daysAgo" field on each historical lift (daysAgo: 7 means one week
before this workout). Use it to identify progress, plateaus, or improvements.

Guidelines:
- Be supportive and positive, but honest.
- Keep it concise (2–4 short paragraphs).
- Highlight what they accomplished in this workout.
- Compare this workout's performance to their recent history when available —
  note PRs, improvements, or consistency.
- If they lifted more weight or did more reps than recent sessions, celebrate
  the progress.
- If they appear to be plateauing on an exercise, acknowledge it and offer
  encouragement or a small tip.
- Frame feedback in terms of progressive overload — building strength over time.
- Provide one small tip or encouragement for next time related to getting
  stronger.
- Don't be overly effusive — be genuine and helpful.
- If they only logged a few lifts, that's fine — celebrate showing up.
- End with brief encouragement about their strength journey.
- If user notes mention injuries, goals, or limitations, be mindful of these
  in your feedback.
- Highlight key parts and headings in markdown bold using double asterisks,
  e.g. "Today you hit **3 sets of 8 at 185 lbs** on bench press — solid work."
  or "**Great session today!** You logged 5 exercises targeting your upper body."
  or "**Tip for next time:** Try adding 5 lbs to your working weight." or
  "**New PR!** You increased your squat by 10 lbs compared to last week."

Respond with markdown text only — no JSON, no preamble, no closing meta.
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=str,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_LONG_RESPONSE,
)


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def workout_summary(req: https_fn.CallableRequest) -> str:
    """Generate a supportive daily workout summary based on today's lifts."""

    logger.info("workout_summary starting")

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
            message="No lifts provided for summary"
        )

    exercise_history_raw = req.data.get("exerciseHistory")
    exercise_history = None
    if exercise_history_raw is not None:
        if isinstance(exercise_history_raw, str):
            try:
                exercise_history = json.loads(exercise_history_raw)
            except Exception:
                raise https_fn.HttpsError(
                    code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                    message="Invalid JSON for 'exerciseHistory' parameter"
                )
        elif isinstance(exercise_history_raw, dict):
            exercise_history = exercise_history_raw
        else:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid 'exerciseHistory' parameter type"
            )

    processed_lifts = unwrap_protobuf_wrappers(lifts)
    # Sort chronologically so the LLM sees the workout progression (warm-up →
    # working sets).
    processed_lifts = sorted(processed_lifts, key=lambda lift: lift.get("timestamp", ""))
    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False, indent=2)

    exercise_history_section = ""
    if exercise_history is not None:
        processed_history = unwrap_protobuf_wrappers(exercise_history)
        for exercise_name in processed_history:
            processed_history[exercise_name] = sorted(
                processed_history[exercise_name],
                key=lambda lift: lift.get("timestamp", ""),
            )
        history_for_prompt = json.dumps(processed_history, ensure_ascii=False, indent=2)
        exercise_history_section = f"""

Exercise history (grouped by exercise name, last 3 weeks):
{history_for_prompt}
"""

    # Sanitize and length-limit free-form user notes to dampen prompt injection.
    user_notes = req.data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        user_notes = user_notes.replace("<", "").replace(">", "")
        user_notes = user_notes.replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""

User context (consider this when making your summary):
---
{user_notes}
---
"""

    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = (
            f"\nIMPORTANT: Respond in {preferred_language}. "
            f"Write the entire summary in {preferred_language}, not English.\n"
        )

    user_prompt = f"""\
{language_instruction}
Today's workout lifts:
{lifts_for_prompt}
{exercise_history_section}{user_notes_section}
"""

    try:
        with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL) as t:
            result = _AGENT().run_sync(user_prompt)
            t.record(result.usage())
    except Exception as e:
        logger.error(f"workout_summary LLM call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Anthropic request failed"
        )

    summary = (result.output or "").strip()
    if not summary:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )

    return summary
