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
        exerciseHistory: Optional dict mapping exercise names to their historical lifts (last 3 weeks)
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

    # Parse optional exerciseHistory param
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

    # Sort lifts in ascending chronological order so the LLM sees the workout
    # progression from earliest to latest (e.g. warm-up → working sets with
    # increasing weight).  The client may send them in any order, so we
    # normalise here.
    processed_lifts = sorted(
        processed_lifts,
        key=lambda lift: lift.get("timestamp", ""),
    )

    logger.info(f"processed_lifts: {processed_lifts}")

    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False, indent=2)

    # Process exercise history if provided
    exercise_history_section = ""
    if exercise_history is not None:
        processed_history = _unwrap_protobuf_wrappers(exercise_history)

        # Sort each exercise's historical lifts ascending by timestamp so the
        # LLM reads the progression from oldest → newest and can correctly
        # identify improvements in weight/reps over time.
        for exercise_name in processed_history:
            processed_history[exercise_name] = sorted(
                processed_history[exercise_name],
                key=lambda lift: lift.get("timestamp", ""),
            )

        logger.info(f"processed_exercise_history: {processed_history}")
        history_for_prompt = json.dumps(processed_history, ensure_ascii=False, indent=2)
        exercise_history_section = f"""
You also have access to the user's recent history (last 3 weeks) for each exercise performed in this workout.
Each historical lift includes a "daysAgo" field indicating how many days before this workout it was performed (e.g., daysAgo: 7 means one week before this workout).
Use this to identify progress, plateaus, or areas where they're getting stronger.

Exercise History (grouped by exercise name):
{history_for_prompt}
"""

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

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # Add user notes section if provided
    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making your summary):
---
{user_notes}
---
"""

    # Add language instruction if preferred language is specified
    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = f"""
IMPORTANT: Respond in {preferred_language}. Write the entire summary in {preferred_language}, not English.
"""

    prompt = f"""
You are a supportive weightlifting coach providing a daily workout summary.
This is a progressive overload weightlifting app. The user's primary goal is to get stronger over time by gradually increasing weight, reps, or sets.
{language_instruction}

You will receive a JSON array of lifts from the workout session:
Example:
[
    {{ "timestamp": "2025-12-25T14:30:00", "exercise": "Bench Press", "weight": 185, "sets": 3, "reps": 8, "units": "lbs" }},
    {{ "timestamp": "2025-12-25T14:45:00", "exercise": "Incline Dumbbell Press", "weight": 60, "sets": 3, "reps": 10, "units": "lbs" }}
]

Your task: Provide a brief, encouraging summary of this workout.

Guidelines:
- Be supportive and positive, but honest
- Keep it concise (2-4 short paragraphs)
- Highlight what they accomplished in this workout
- Compare this workout's performance to their recent history when available — note PRs, improvements, or consistency
- If they lifted more weight or did more reps than recent sessions, celebrate the progress
- If they appear to be plateauing on an exercise, acknowledge it and offer encouragement or a small tip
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
    Example: **New PR!** You increased your squat by 10 lbs compared to last week.
{exercise_history_section}
{user_notes_section}

Workout lifts:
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
