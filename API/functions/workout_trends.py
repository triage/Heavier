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

    prompt = f"""

    You are a strength coach and data analyst
    This is a weightlifting app focused on progressive overload.
    Accept a JSON array of recent lifts (last ~2 weeks)
    Example:
    [
            {{ timestamp: "2025-12-25", exercise: "Include Bench Press", weight: 140, sets: 3, reps: 15, units: "lbs" }},
            {{ timestamp: "2025-12-24", exercise: "Incline Dumbbell Press", weight: 200, sets: 2, reps: 8, units: "lbs" }},
            {{ timestamp: "2025-12-23", exercise: "Barbell Row", weight: 205, sets: 1, reps: 8, units: "lbs" }}
    ]

    Return: concise, no-fluff, no-frills, to-the-point, unformatted text describing trends, progress, weaknesses, and recommendations.
    Analyze historical weekly training split and anticipate which muscle group they will work.
    Example: [push,pull,legs], [push(upper), push(lower), pull(upper), pull(lower)]
    Suggestion: Begin with a recommendation of today's muscle group
    Suggestion: (optional) Identify when they are missing muscle groups
    Suggestion: Analyze training volume and intensity
    Suggestion: Provide actionable advice for next sessions
    Suggestion: Look for evidence of progressive overload
    Suggestion: Notice when they hit a plateau. Help them push through.
    Suggestion: Provide some encouragement
    Highlight key parts and headings in markdown bold, example: 
        Example: Over the past two weeks **you've steadily increased volume** on pressing movements, but **horizontal pulling has lagged behind**.
        Example: **Highlights:**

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
