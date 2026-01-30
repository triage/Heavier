from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re

from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from shared_params import ANTHROPIC_API_KEY


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def workout_summary(req: https_fn.CallableRequest) -> str:
    """
    Generate a supportive daily workout summary based on today's lifts.

    Parameters:
        lifts: Array of lift objects from today's workout
        userNotes: Optional user context/notes

    Returns:
        Markdown-formatted workout summary from a supportive but honest coach
    """

    logger.info("workout_summary starting")

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )

    # Parse lifts param (accept JSON string or list)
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

    # Defensive unwrap for protobuf wrapper types and numeric strings
    _INT_RE = re.compile(r"^-?\d+$")
    _FLOAT_RE = re.compile(r"^-?\d+\.\d+$")

    def _unwrap_protobuf_wrappers(obj):
        if isinstance(obj, dict):
            # unwrap google.protobuf.*Value wrappers
            if "@type" in obj and "value" in obj:
                return _unwrap_protobuf_wrappers(obj["value"])
            return {k: _unwrap_protobuf_wrappers(v) for k, v in obj.items()}
        if isinstance(obj, list):
            return [_unwrap_protobuf_wrappers(v) for v in obj]
        if isinstance(obj, str):
            s = obj.strip()
            if _INT_RE.match(s):
                try:
                    return int(s)
                except Exception:
                    return obj
            if _FLOAT_RE.match(s):
                try:
                    return float(s)
                except Exception:
                    return obj
            return obj
        return obj

    processed_lifts = _unwrap_protobuf_wrappers(lifts)
    logger.info(f"processed_lifts: {processed_lifts}")

    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False, indent=2)

    # Optional `userNotes` parameter for additional context
    user_notes = req.data.get("userNotes", "")
    # Sanitize and limit user notes to prevent prompt injection
    if user_notes:
        # Enforce 200 character limit
        user_notes = str(user_notes)[:200]
        # Remove any XML-like tags or special characters that could be used for prompt injection
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        # Wrap in delimiters to clearly separate user content from instructions
        user_notes = user_notes.strip()

    # Add user notes section if provided
    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making your summary):
---
{user_notes}
---
"""

    prompt = f"""
You are a supportive weightlifting coach providing a daily workout summary.
This is a progressive overload weightlifting app. The user's primary goal is to get stronger over time by gradually increasing weight, reps, or sets.

You will receive a JSON array of lifts from today's workout session:
Example:
[
    {{ "timestamp": "2025-12-25T14:30:00", "exercise": "Bench Press", "weight": 185, "sets": 3, "reps": 8, "units": "lbs" }},
    {{ "timestamp": "2025-12-25T14:45:00", "exercise": "Incline Dumbbell Press", "weight": 60, "sets": 3, "reps": 10, "units": "lbs" }}
]

Your task: Provide a brief, encouraging summary of today's workout.

Guidelines:
- Be supportive and positive, but honest
- Keep it concise (2-4 short paragraphs)
- Highlight what they accomplished today
- Note total volume or number of exercises if relevant
- Mention any particularly impressive lifts
- Frame feedback in terms of progressive overload - building strength over time
- Provide one small tip or encouragement for next time related to getting stronger
- Don't be overly effusive - be genuine and helpful
- If they only logged a few lifts, that's fine - celebrate showing up and putting in the work
- End with brief encouragement about their strength journey
- If user notes mention injuries, goals, or limitations, be mindful of these in your feedback
- Highlight key parts and headings in markdown bold using double asterisks, example:
    Example: Today you hit **3 sets of 8 at 185 lbs** on bench press — solid work.
    Example: **Great session today!** You logged 5 exercises targeting your upper body.
    Example: **Tip for next time:** Try adding 5 lbs to your working weight.

{user_notes_section}

Today's lifts:
{lifts_for_prompt}
"""

    logger.info("sending prompt to model")
    logger.info(prompt)
    try:
        message = client.messages.create(
            model=CLAUDE_SONNET_MODEL,
            max_tokens=MAX_TOKENS_LONG_RESPONSE,
            messages=[{"role": "user", "content": prompt}]
        )
    except Exception as e:
        logger.error(f"Anthropic call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Anthropic request failed"
        )

    try:
        response = message.content[0].text
    except Exception as e:
        logger.error(f"Malformed model response: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Malformed model response"
        )

    # Strip markdown code blocks if present
    response = response.replace("```json", "")
    response = response.replace("```", "")

    cleaned = (response or "").strip()
    if not cleaned:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )

    return cleaned
