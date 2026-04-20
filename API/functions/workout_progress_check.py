from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re

from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from shared_params import ANTHROPIC_API_KEY


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def workout_progress_check(req: https_fn.CallableRequest) -> str:
    """
    Generate a brief mid-workout progress check-in (5 sentences max).

    Parameters:
        lifts: Array of lift objects logged so far today. Each lift may include
               an optional 'movementType' field (push, pull, legs, core, etc.)
               to help identify muscle groups covered.
        userNotes: Optional user context/notes (max 200 chars)
        preferredLanguage: Optional BCP-47 language tag for the response

    Returns:
        Plain-text check-in suitable for Siri to read aloud: what muscle groups
        have been trained, what's missing, and one concrete suggestion if needed.
    """

    logger.info("workout_progress_check starting")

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
            message="No lifts provided for progress check"
        )

    # Defensive unwrap for protobuf wrapper types and numeric strings
    _INT_RE = re.compile(r"^-?\d+$")
    _FLOAT_RE = re.compile(r"^-?\d+\.\d+$")

    def _unwrap_protobuf_wrappers(obj):
        if isinstance(obj, dict):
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

    # Sort ascending so the LLM sees the workout in chronological order
    processed_lifts = sorted(
        processed_lifts,
        key=lambda lift: lift.get("timestamp", ""),
    )

    logger.info(f"processed_lifts: {processed_lifts}")

    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False, indent=2)

    # Optional `userNotes` parameter
    user_notes = req.data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        # Sanitize to prevent prompt injection
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (factor this into your check-in):
---
{user_notes}
---
"""

    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = f"""
IMPORTANT: Respond in {preferred_language}. Write the entire response in {preferred_language}, not English.
"""

    prompt = f"""
You are a brief, practical weightlifting coach giving a quick mid-workout check-in.
This is a progressive overload weightlifting app. The user is still at the gym and wants a fast status update.
{language_instruction}

You will receive a JSON array of lifts logged so far today. Each lift includes the exercise name and optionally a movementType (push, pull, legs, core, etc.).

Your task: Give an extremely brief check-in — 5 sentences maximum — that covers:
1. Identify the workout focus from the movement types present (e.g. push day, pull day, leg day, core work, or a combination)
2. How well the user has covered the muscles within that focus so far
3. One concrete suggestion for what to add before finishing, based on their current workout focus — do not suggest switching to a different movement type

Guidelines:
- Plain conversational text only — no markdown, no bullet points, no asterisks, no bold
- 5 sentences maximum — be direct and concise
- Speak like a coach giving a quick heads-up between sets
- Respect the user's intended workout split — if they are doing push exercises, do not flag missing pull or leg work
- Base your analysis on exercise names and movementType when provided
- If the workout looks complete for its focus, say so briefly and encourage them to wrap up
- Do not recap every individual exercise — focus on the overall picture
- If user notes mention injuries, specific goals, or limitations, factor those in
{user_notes_section}

Lifts logged so far today:
{lifts_for_prompt}
"""

    logger.info("sending prompt to model")
    logger.info(prompt)
    try:
        message = client.messages.create(
            model=CLAUDE_HAIKU_MODEL,
            max_tokens=MAX_TOKENS_DEFAULT,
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

    cleaned = (response or "").strip()
    if not cleaned:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )

    return cleaned
