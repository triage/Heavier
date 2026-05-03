from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re

from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from shared_params import ANTHROPIC_API_KEY


@https_fn.on_request(secrets=[ANTHROPIC_API_KEY])
def workout_summary_stream(req: https_fn.Request) -> https_fn.Response:
    """
    Stream a workout summary using Server-Sent Events (SSE).

    This is the streaming variant of the workout_summary callable function.
    The existing callable is unchanged — this is a new, non-breaking endpoint.

    Parameters (JSON body):
        lifts: Array of lift objects from today's workout
        exerciseHistory: Optional dict mapping exercise names to their historical lifts (last 3 weeks)
        userNotes: Optional user context/notes
        preferredLanguage: Optional BCP-47 language tag

    Returns:
        text/event-stream with data: {"text": "<chunk>"} events, terminated by data: [DONE]
    """
    if req.method != "POST":
        return https_fn.Response("Method Not Allowed", status=405)

    logger.info("workout_summary_stream starting")

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    data = req.get_json(silent=True) or {}

    lifts_raw = data.get("lifts")
    if lifts_raw is None:
        return https_fn.Response(
            json.dumps({"error": "Missing required 'lifts' parameter"}),
            status=400,
            content_type="application/json",
        )

    # Parse lifts param (accept JSON string or list)
    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            return https_fn.Response(
                json.dumps({"error": "Invalid JSON for 'lifts' parameter"}),
                status=400,
                content_type="application/json",
            )
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        return https_fn.Response(
            json.dumps({"error": "Invalid 'lifts' parameter type"}),
            status=400,
            content_type="application/json",
        )

    if len(lifts) == 0:
        return https_fn.Response(
            json.dumps({"error": "No lifts provided for summary"}),
            status=400,
            content_type="application/json",
        )

    # Parse optional exerciseHistory param
    exercise_history_raw = data.get("exerciseHistory")
    exercise_history = None
    if exercise_history_raw is not None:
        if isinstance(exercise_history_raw, str):
            try:
                exercise_history = json.loads(exercise_history_raw)
            except Exception:
                return https_fn.Response(
                    json.dumps({"error": "Invalid JSON for 'exerciseHistory' parameter"}),
                    status=400,
                    content_type="application/json",
                )
        elif isinstance(exercise_history_raw, dict):
            exercise_history = exercise_history_raw
        else:
            return https_fn.Response(
                json.dumps({"error": "Invalid 'exerciseHistory' parameter type"}),
                status=400,
                content_type="application/json",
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
    user_notes = data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    # Optional `preferredLanguage` parameter
    preferred_language = data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making your summary):
---
{user_notes}
---
"""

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

    logger.info("sending prompt to model (streaming)")

    def generate():
        try:
            with client.messages.stream(
                model=CLAUDE_SONNET_MODEL,
                max_tokens=MAX_TOKENS_LONG_RESPONSE,
                messages=[{"role": "user", "content": prompt}],
            ) as stream:
                for text in stream.text_stream:
                    yield f"data: {json.dumps({'text': text})}\n\n"
            yield "data: [DONE]\n\n"
        except Exception as e:
            logger.error(f"Streaming error: {e}")
            yield f"data: {json.dumps({'error': 'Streaming failed'})}\n\n"

    return https_fn.Response(
        generate(),
        status=200,
        content_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
            "Connection": "keep-alive",
        },
    )
