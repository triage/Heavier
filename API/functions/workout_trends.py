from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re

from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from shared_params import ANTHROPIC_API_KEY
from exercise_recommendations import get_missing_movement_types, get_recommended_exercises_by_movement_type


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def workout_trends(req: https_fn.CallableRequest) -> str:

    logger.info("exercise_trends starting")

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

    # Parse optional trainingSplit param (accept JSON string or list)
    training_split = None
    training_split_raw = req.data.get("trainingSplit")
    if training_split_raw is not None:
        if isinstance(training_split_raw, str):
            try:
                training_split = json.loads(training_split_raw)
            except Exception:
                raise https_fn.HttpsError(
                    code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                    message="Invalid JSON for 'trainingSplit' parameter"
                )
        elif isinstance(training_split_raw, list):
            training_split = training_split_raw
        else:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid 'trainingSplit' parameter type"
            )

    # Parse optional movementTypeRecommendation param (accept JSON string or list)
    movement_type_recommendation = None
    movement_type_recommendation_raw = req.data.get("movementTypeRecommendation")
    if movement_type_recommendation_raw is not None:
        if isinstance(movement_type_recommendation_raw, str):
            try:
                movement_type_recommendation = json.loads(movement_type_recommendation_raw)
            except Exception:
                raise https_fn.HttpsError(
                    code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                    message="Invalid JSON for 'movementTypeRecommendation' parameter"
                )
        elif isinstance(movement_type_recommendation_raw, list):
            movement_type_recommendation = movement_type_recommendation_raw
        else:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid 'movementTypeRecommendation' parameter type"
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

    # Process trainingSplit if provided
    training_split_section = ""
    training_split_directions = ""
    missing_exercises_section = ""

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
"""
        training_split_section = f"""
Historical Training Split:
{training_split_for_prompt}
"""

        # Detect missing movement types and suggest exercises
        missing_movement_types = get_missing_movement_types(processed_training_split, lookback_days=14)
        logger.info(f"missing_movement_types: {missing_movement_types}")

        if missing_movement_types:
            # Build exercise suggestions for missing movement types
            exercise_suggestions = {}
            for movement_type in missing_movement_types:
                exercises = get_recommended_exercises_by_movement_type(movement_type, count=5)
                exercise_suggestions[movement_type] = exercises

            exercise_suggestions_json = json.dumps(exercise_suggestions, ensure_ascii=False, indent=2)
            missing_exercises_section = f"""
Missing Movement Types Detected: {', '.join(missing_movement_types)}

Suggested Exercises for Missing Movement Types:
{exercise_suggestions_json}

IMPORTANT: The user has NOT trained these movement types in the past 2 weeks. You MUST highlight this gap and provide specific exercise recommendations from the suggested list above to help them balance their training.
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

    # Add user notes section if provided
    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making recommendations):
---
{user_notes}
---
"""

    prompt = f"""

    You are a strength coach and data analyst
    This is a weightlifting app focused on progressive overload.
    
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
    Suggestion: If there are missing movement types, create a dedicated section suggesting 3-5 specific exercises to help them start training that muscle group
    Highlight key parts and headings in markdown bold, example:
        Example: Over the past two weeks **you've steadily increased volume** on pressing movements, but **horizontal pulling has lagged behind**.
        Example: **Highlights:**
        Example: **Missing Muscle Groups:** You haven't trained [movement type] in the past 2 weeks. Try adding: [exercise 1], [exercise 2], [exercise 3]
{training_split_section}
{missing_exercises_section}
{movement_type_focus_section}
{user_notes_section}
Input lifts:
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
    
