from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re

from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from shared_params import ANTHROPIC_API_KEY


@https_fn.on_request(secrets=[ANTHROPIC_API_KEY])
def workout_trends_stream(req: https_fn.Request) -> https_fn.Response:
    """
    Stream a workout trends analysis using Server-Sent Events (SSE).

    This is the streaming variant of the workout_trends callable function.
    The existing callable is unchanged — this is a new, non-breaking endpoint.

    The client should first call the movement_type_recommendation callable to obtain
    the movementTypeRecommendation, then pass it here along with the lifts.

    Parameters (JSON body):
        lifts: Array of lift objects from the past ~2 weeks
        movementTypeRecommendation: Optional list of recommended movement types (from movement_type_recommendation)
        trainingSplit: Optional list of {date, movementTypes} objects
        userNotes: Optional user context/notes
        preferredLanguage: Optional BCP-47 language tag

    Returns:
        text/event-stream with data: {"text": "<chunk>"} events, terminated by data: [DONE]
    """
    if req.method != "POST":
        return https_fn.Response("Method Not Allowed", status=405)

    logger.info("workout_trends_stream starting")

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

    # Parse optional trainingSplit param
    training_split = None
    training_split_raw = data.get("trainingSplit")
    if training_split_raw is not None:
        if isinstance(training_split_raw, str):
            try:
                training_split = json.loads(training_split_raw)
            except Exception:
                return https_fn.Response(
                    json.dumps({"error": "Invalid JSON for 'trainingSplit' parameter"}),
                    status=400,
                    content_type="application/json",
                )
        elif isinstance(training_split_raw, list):
            training_split = training_split_raw
        else:
            return https_fn.Response(
                json.dumps({"error": "Invalid 'trainingSplit' parameter type"}),
                status=400,
                content_type="application/json",
            )

    # Parse optional movementTypeRecommendation param
    movement_type_recommendation = None
    movement_type_recommendation_raw = data.get("movementTypeRecommendation")
    if movement_type_recommendation_raw is not None:
        if isinstance(movement_type_recommendation_raw, str):
            try:
                movement_type_recommendation = json.loads(movement_type_recommendation_raw)
            except Exception:
                return https_fn.Response(
                    json.dumps({"error": "Invalid JSON for 'movementTypeRecommendation' parameter"}),
                    status=400,
                    content_type="application/json",
                )
        elif isinstance(movement_type_recommendation_raw, list):
            movement_type_recommendation = movement_type_recommendation_raw
        else:
            return https_fn.Response(
                json.dumps({"error": "Invalid 'movementTypeRecommendation' parameter type"}),
                status=400,
                content_type="application/json",
            )

    # Optional `preferredLanguage` parameter
    preferred_language = data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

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
    logger.info(f"processed_lifts: {processed_lifts}")
    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False, indent=2)

    # Process trainingSplit if provided
    training_split_section = ""
    training_split_directions = ""
    if training_split is not None:
        processed_training_split = _unwrap_protobuf_wrappers(training_split)
        logger.info(f"processed_training_split: {processed_training_split}")
        training_split_for_prompt = json.dumps(processed_training_split, ensure_ascii=False, indent=2)
        training_split_directions = """
    You may also receive a historical Training Split containing dates and their associated movementTypes:
    Example:
    [
            { date: "2025-12-25", movementTypes: ["push", "core"] },
            { date: "2025-12-24", movementTypes: ["pull"] },
            { date: "2025-12-23", movementTypes: ["legs"] }
    ]

    Use the training split to understand their structured workout schedule and movement type patterns.
    Some users may do two "leg day" in their training split: one focused on quadriceps (push) and another on glutes/hamstrings (pull).
"""
        training_split_section = f"""
Historical Training Split:
{training_split_for_prompt}
"""

    # Optional `userNotes` parameter for additional context
    user_notes = data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    # Process movementTypeRecommendation if provided
    movement_type_focus_section = ""
    if movement_type_recommendation is not None:
        processed_movement_type_recommendation = _unwrap_protobuf_wrappers(movement_type_recommendation)
        logger.info(f"processed_movement_type_recommendation: {processed_movement_type_recommendation}")
        movement_type_recommendation_for_prompt = json.dumps(processed_movement_type_recommendation, ensure_ascii=False, indent=2)
        movement_type_focus_section = f"""
Recommended Movement Types for Today:
{movement_type_recommendation_for_prompt}

IMPORTANT: Focus your analysis and recommendations ONLY on exercises and lifts related to these movement types. Ignore or de-emphasize lifts from other movement types.
"""

    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making recommendations):
---
{user_notes}
---
"""

    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = f"""
IMPORTANT: Respond in {preferred_language}. Write the entire analysis in {preferred_language}, not English.
"""

    prompt = f"""

    You are a strength coach and data analyst
    This is a weightlifting app focused on progressive overload.
    {language_instruction}
    You will receive a JSON array of recent lifts (last ~2 weeks):
    Example:
    [
            {{ timestamp: "2025-12-25", exercise: "Include Bench Press", weight: 140, sets: 3, reps: 15, units: "lbs" }},
            {{ timestamp: "2025-12-24", exercise: "Incline Dumbbell Press", weight: 200, sets: 2, reps: 8, units: "lbs" }},
            {{ timestamp: "2025-12-23", exercise: "Barbell Row", weight: 205, sets: 1, reps: 8, units: "lbs" }}
    ]
{training_split_directions}

    Return: concise, unformatted text describing trends, progress, weaknesses, and recommendations.
    Focus on the recommended muscle group or movement type for today based on their training split
    Suggestion: Begin with a recommendation of today's muscle group/movement type
    Suggestion: (optional) Identify when they deviated from or missed planned movementTypes
    Suggestion: Analyze training volume and intensity per movement type
    Suggestion: Provide actionable advice for next sessions
    Suggestion: Look for evidence of progressive overload
    Suggestion: Notice when they hit a plateau
    Suggestion: Provide some encouragement
    Suggestion: Consider a training split for "leg day" could also be "push" that works quadriceps or "pull" targeting glutes/hamstrings
    Highlight key parts and headings in markdown bold, example:
        Example: Over the past two weeks **you've steadily increased volume** on pressing movements, but **horizontal pulling has lagged behind**.
        Example: **Highlights:**
{training_split_section}
{movement_type_focus_section}
{user_notes_section}
Input lifts:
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
