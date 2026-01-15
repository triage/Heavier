from openai import OpenAI
from firebase_functions import https_fn, logger
from flask import Response

import json
import re
from shared_params import OPENAI_API_KEY


@https_fn.on_call()
def workout_trends(req: https_fn.CallableRequest) -> Response | str:

    logger.info("exercise_trends starting")

    client = OpenAI(api_key=OPENAI_API_KEY.value)

    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        return https_fn.Response("Missing required 'lifts' parameter", status=400)

    # Parse lifts param (accept JSON string or list)
    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            return https_fn.Response("Invalid JSON for 'lifts' parameter", status=400)
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        return https_fn.Response("Invalid 'lifts' parameter type", status=400)

    # Parse optional trainingSplit param (accept JSON string or list)
    training_split = None
    training_split_raw = req.data.get("trainingSplit")
    if training_split_raw is not None:
        if isinstance(training_split_raw, str):
            try:
                training_split = json.loads(training_split_raw)
            except Exception:
                return https_fn.Response("Invalid JSON for 'trainingSplit' parameter", status=400)
        elif isinstance(training_split_raw, list):
            training_split = training_split_raw
        else:
            return https_fn.Response("Invalid 'trainingSplit' parameter type", status=400)

    # Parse optional movementTypeRecommendation param (accept JSON string or list)
    movement_type_recommendation = None
    movement_type_recommendation_raw = req.data.get("movementTypeRecommendation")
    if movement_type_recommendation_raw is not None:
        if isinstance(movement_type_recommendation_raw, str):
            try:
                movement_type_recommendation = json.loads(movement_type_recommendation_raw)
            except Exception:
                return https_fn.Response("Invalid JSON for 'movementTypeRecommendation' parameter", status=400)
        elif isinstance(movement_type_recommendation_raw, list):
            movement_type_recommendation = movement_type_recommendation_raw
        else:
            return https_fn.Response("Invalid 'movementTypeRecommendation' parameter type", status=400)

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
    Highlight key parts and headings in markdown bold, example: 
        Example: Over the past two weeks **you've steadily increased volume** on pressing movements, but **horizontal pulling has lagged behind**.
        Example: **Highlights:**
{training_split_section}
{movement_type_focus_section}

Input lifts:
{lifts_for_prompt}
"""

    logger.info("sending prompt to model")
    logger.info(prompt)
    try:
        chat_completion = client.chat.completions.create(
            messages=[{"role": "user", "content": prompt}],
            model="gpt-4o-mini",
        )
    except Exception as e:
        logger.error(f"OpenAI call failed: {e}")
        return https_fn.Response("OpenAI request failed", status=500)

    try:
        response = chat_completion.choices[0].message.content
    except Exception as e:
        logger.error(f"Malformed model response: {e}")
        return https_fn.Response("Malformed model response", status=500)

    cleaned = (response or "").strip()
    if not cleaned:
        return https_fn.Response("Empty response from model", status=500)

    return cleaned
    
