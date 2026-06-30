from firebase_functions import https_fn, logger

import json

from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from shared_params import ANTHROPIC_API_KEY
from llm_agents import lazy_agent, stream_sse
from utils import unwrap_protobuf_wrappers

FUNCTION_NAME = "workout_summary_stream"


_SYSTEM_PROMPT = """\
You are a supportive weightlifting coach providing a brief, encouraging daily
workout summary. This is a progressive overload weightlifting app — the user's
primary goal is to get stronger over time by gradually increasing weight, reps,
or sets.

You will receive a JSON array of lifts from today's session. You may also
receive recent history (last 3 weeks) for each exercise performed, with a
"daysAgo" field on each historical lift (daysAgo: 7 means one week before this
workout).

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
- Highlight key parts and headings in markdown bold using double asterisks.

Respond with markdown text only — no JSON, no preamble.
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=str,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_LONG_RESPONSE,
)


@https_fn.on_request(secrets=[ANTHROPIC_API_KEY])
def workout_summary_stream(req: https_fn.Request) -> https_fn.Response:
    """Stream a daily workout summary via Server-Sent Events.

    SSE wire format:
        data: {"text": "<chunk>"}\\n\\n
        ...
        data: [DONE]\\n\\n
    """
    if req.method != "POST":
        return https_fn.Response("Method Not Allowed", status=405)

    logger.info("workout_summary_stream starting")

    data = req.get_json(silent=True) or {}

    lifts_raw = data.get("lifts")
    if lifts_raw is None:
        return _json_error("Missing required 'lifts' parameter", 400)

    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            return _json_error("Invalid JSON for 'lifts' parameter", 400)
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        return _json_error("Invalid 'lifts' parameter type", 400)

    if len(lifts) == 0:
        return _json_error("No lifts provided for summary", 400)

    exercise_history_raw = data.get("exerciseHistory")
    exercise_history = None
    if exercise_history_raw is not None:
        if isinstance(exercise_history_raw, str):
            try:
                exercise_history = json.loads(exercise_history_raw)
            except Exception:
                return _json_error("Invalid JSON for 'exerciseHistory' parameter", 400)
        elif isinstance(exercise_history_raw, dict):
            exercise_history = exercise_history_raw
        else:
            return _json_error("Invalid 'exerciseHistory' parameter type", 400)

    processed_lifts = unwrap_protobuf_wrappers(lifts)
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

    user_notes = data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        user_notes = user_notes.replace("<", "").replace(">", "")
        user_notes = user_notes.replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    preferred_language = data.get("preferredLanguage", "")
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

    return https_fn.Response(
        stream_sse(
            _AGENT(),
            user_prompt,
            function_name=FUNCTION_NAME,
            model_id=CLAUDE_SONNET_MODEL,
        ),
        status=200,
        content_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
            "Connection": "keep-alive",
        },
    )


def _json_error(message: str, status: int) -> https_fn.Response:
    return https_fn.Response(
        json.dumps({"error": message}),
        status=status,
        content_type="application/json",
    )
