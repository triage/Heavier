from firebase_functions import https_fn, logger

import json

from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from shared_params import ANTHROPIC_API_KEY
from llm_agents import lazy_agent, stream_sse
from utils import unwrap_protobuf_wrappers

FUNCTION_NAME = "workout_trends_stream"


_SYSTEM_PROMPT = """\
You are a strength training coach and data analyst for a weightlifting app
focused on progressive overload.

You will receive a JSON array of recent lifts (last ~2 weeks), and may also
receive a historical Training Split with dates and their associated
movementTypes, plus a recommended movement type for today and optional
free-form user notes.

Return 1–3 short paragraphs of concise text describing trends, progress,
weaknesses, and recommendations. Focus on the recommended muscle group or
movement type for today based on their training split.

Suggestions:
- Begin with a recommendation of today's muscle group / movement type.
- (Optional) Identify over-training a muscle group.
- Analyze training volume and intensity.
- Identify when they hit a plateau, and provide advice to bust through.
- Provide some encouragement.
- A "leg day" in the training split could also be "push" (quadriceps) or
  "pull" (glutes/hamstrings).

Highlight key parts and headings in markdown bold, e.g.
"Over the past two weeks **you've steadily increased volume** on pressing
movements, but **horizontal pulling has lagged behind**." or "**Highlights:**".

Respond with markdown text only — no JSON, no preamble.
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=str,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_LONG_RESPONSE,
)


def _parse_json_or_list_param(raw, name: str):
    if isinstance(raw, str):
        try:
            return json.loads(raw)
        except Exception:
            return None, _json_error(f"Invalid JSON for '{name}' parameter", 400)
    if isinstance(raw, list):
        return raw, None
    return None, _json_error(f"Invalid '{name}' parameter type", 400)


@https_fn.on_request(secrets=[ANTHROPIC_API_KEY])
def workout_trends_stream(req: https_fn.Request) -> https_fn.Response:
    """Stream a workout trends analysis via Server-Sent Events.

    SSE wire format:
        data: {"text": "<chunk>"}\\n\\n
        ...
        data: [DONE]\\n\\n
    """
    if req.method != "POST":
        return https_fn.Response("Method Not Allowed", status=405)

    logger.info("workout_trends_stream starting")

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

    training_split = None
    if (raw := data.get("trainingSplit")) is not None:
        parsed, err = _parse_json_or_list_param(raw, "trainingSplit")
        if err is not None:
            return err
        training_split = parsed

    movement_type_recommendation = None
    if (raw := data.get("movementTypeRecommendation")) is not None:
        parsed, err = _parse_json_or_list_param(raw, "movementTypeRecommendation")
        if err is not None:
            return err
        movement_type_recommendation = parsed

    preferred_language = data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    processed_lifts = unwrap_protobuf_wrappers(lifts)
    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False, indent=2)

    training_split_section = ""
    if training_split is not None:
        processed = unwrap_protobuf_wrappers(training_split)
        training_split_section = f"""

Historical Training Split:
{json.dumps(processed, ensure_ascii=False, indent=2)}
"""

    movement_type_focus_section = ""
    if movement_type_recommendation is not None:
        processed = unwrap_protobuf_wrappers(movement_type_recommendation)
        movement_type_focus_section = f"""

Recommended movement types for today:
{json.dumps(processed, ensure_ascii=False, indent=2)}

IMPORTANT: Focus your analysis and recommendations ONLY on exercises and lifts
related to these movement types. Ignore or de-emphasize lifts from other
movement types.
"""

    user_notes = data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        user_notes = user_notes.replace("<", "").replace(">", "")
        user_notes = user_notes.replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""

User context (consider this when making recommendations):
---
{user_notes}
---
"""

    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = (
            f"\nIMPORTANT: Respond in {preferred_language}. "
            f"Write the entire analysis in {preferred_language}, not English.\n"
        )

    user_prompt = f"""\
{language_instruction}
Input lifts:
{lifts_for_prompt}
{training_split_section}{movement_type_focus_section}{user_notes_section}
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
