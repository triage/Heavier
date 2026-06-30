from firebase_functions import https_fn, logger

import json

from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from shared_params import ANTHROPIC_API_KEY
from llm_agents import lazy_agent
from usage_logger import track
from utils import unwrap_protobuf_wrappers

FUNCTION_NAME = "workout_trends"


_SYSTEM_PROMPT = """\
You are a strength coach and data analyst for a weightlifting app focused on
progressive overload.

You will receive a JSON array of recent lifts (last ~2 weeks), e.g.:
[
  { "timestamp": "2025-12-25", "exercise": "Incline Bench Press", "weight": 140, "sets": 3, "reps": 15, "units": "lbs" },
  { "timestamp": "2025-12-24", "exercise": "Incline Dumbbell Press", "weight": 200, "sets": 2, "reps": 8, "units": "lbs" },
  { "timestamp": "2025-12-23", "exercise": "Barbell Row", "weight": 205, "sets": 1, "reps": 8, "units": "lbs" }
]

You may also receive a historical Training Split with dates and their
associated movementTypes, plus a recommended movement type for today and
optional free-form user notes.

Return: concise text describing trends, progress, weaknesses, and
recommendations. Focus on the recommended muscle group or movement type for
today based on their training split.

Suggestions:
- Begin with a recommendation of today's muscle group / movement type.
- (Optional) Identify when they deviated from or missed planned movementTypes.
- Analyze training volume and intensity per movement type.
- Provide actionable advice for next sessions.
- Look for evidence of progressive overload.
- Notice when they hit a plateau.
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


def _parse_list_or_dict_param(raw, name: str, allow_dict: bool = False):
    """Accept either a list, dict (if allow_dict), or a JSON-encoded string."""
    if isinstance(raw, str):
        try:
            return json.loads(raw)
        except Exception:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message=f"Invalid JSON for '{name}' parameter",
            )
    if isinstance(raw, list):
        return raw
    if allow_dict and isinstance(raw, dict):
        return raw
    raise https_fn.HttpsError(
        code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
        message=f"Invalid '{name}' parameter type",
    )


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def workout_trends(req: https_fn.CallableRequest) -> str:
    logger.info("workout_trends starting")

    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )
    lifts = _parse_list_or_dict_param(lifts_raw, "lifts")

    training_split = None
    if (raw := req.data.get("trainingSplit")) is not None:
        training_split = _parse_list_or_dict_param(raw, "trainingSplit")

    movement_type_recommendation = None
    if (raw := req.data.get("movementTypeRecommendation")) is not None:
        movement_type_recommendation = _parse_list_or_dict_param(
            raw, "movementTypeRecommendation"
        )

    preferred_language = req.data.get("preferredLanguage", "")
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

    # Sanitize and length-limit user notes (prompt-injection dampening).
    user_notes = req.data.get("userNotes", "")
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

    try:
        with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL) as t:
            result = _AGENT().run_sync(user_prompt)
            t.record(result.usage())
    except Exception as e:
        logger.error(f"workout_trends LLM call failed: {e}")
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
