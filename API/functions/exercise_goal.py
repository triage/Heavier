from openai import OpenAI
from firebase_functions import https_fn, logger
from flask import Response

import json
from shared_params import OPENAI_API_KEY
import re

@https_fn.on_call()
def exercise_goal(req: https_fn.CallableRequest) -> Response | dict[str, str | None]:
    """Parse a user's goal text into a structured JSON object using OpenAI.

    Returns fields: goal, targetWeight, reps, sets, exercise (resolved), movementType, timeframe
    """

    logger.info(f"starting")

    client = OpenAI(
        api_key=OPENAI_API_KEY.value,  # This is the default and can be omitted
    )

    # Require the `lifts` parameter (must not be None)
    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        return https_fn.Response("Missing required 'lifts' parameter", status=400)

    logger.info(f"lifts: {lifts_raw}")

    lifts = None
    # If the client sends a JSON string, parse it
    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            return https_fn.Response("Invalid JSON for 'lifts' parameter", status=400)
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        return https_fn.Response("Invalid 'lifts' parameter type", status=400)

    # Basic validation: each lift should be a dict with optional keys weight,reps,sets
    # if not isinstance(lifts, list) or any(not isinstance(l, dict) for l in lifts):
        # return https_fn.Response("'lifts' must be an array of objects", status=400)

    # Include lifts in the prompt so the model can consider them when producing goals
    _INT_RE = re.compile(r"^-?\d+$")
    _FLOAT_RE = re.compile(r"^-?\d+\.\d+$")

    def _unwrap_protobuf_wrappers(obj):
        # Recursively unwrap protobuf wrapper objects like:
        # {'@type': 'type.googleapis.com/google.protobuf.Int64Value', 'value': '45'}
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
    logger.info(f"processed lifts:${processed_lifts}")
    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False)

    # If we have a lifts history, use the progressive-overload prompt to recommend a daily goal
    if lifts is not None:
        prompt = f"""
        You are a JSON generator
        Weightlifting
        Progressive overload
        Recommend my daily goal based on previous lifts
        Suggestion: Either increase weight or reps
        Suggestion: When you increase weight, you probably decrease reps
        Suggestion: Respect rep ranges 3-5, 5-8, 8-12, 12-15
        Suggestion: If a lifter decreases in reps over sets, goal should be to do identical sets
        Suggestion: Retain total # of sets
        Suggestion: Identify warmup sets and ignore them
        Input: recent lifts, bucketed by date
        Analyze and respond with today's goal in JSON: {{ weight, reps, sets, change }}
        Respond with ONLY valid JSON.
        No markdown.
        No comments.
        No trailing commas.
        ---
        Example:
        =====
          [
              {{
                "date": "2025-12-10",
                "total_sets": 3,
                "lifts": [
                    {{ weight: 140, sets: 1, reps: 15, units: "lbs" }},
                    {{ weight: 200, sets: 2, reps: 8, units: "lbs" }},
                    {{ weight: 205, sets: 1, reps: 8, units: "lbs" }}]
                ]
              }},
              {{
                "date": "2025-12-08",
                "total_sets": 3,
                "lifts": [
                    {{ weight: 145, sets: 1, reps: 15, units: "lbs" }},
                    {{ weight: 195, sets: 1, reps: 9, units: "lbs" }},
                    {{ weight: 195, sets: 1, reps: 8, units: "lbs" }},
                    {{ weight: 195, sets: 1, reps: 7, units: "lbs" }}]
                ]
              }},
          ]
        =====
        Example output: {{ weight: 200, sets: 3, reps: 7, change: "weight_increase" }}
        ---
        Input below:
        {lifts_for_prompt}
        """

        logger.info(f"prompt: {prompt}")
    else:
        # If lifts is None, return an error (require lifts to be provided).
        return https_fn.Response("Missing required 'lifts' data", status=400)


    chat_completion = client.chat.completions.create(
         messages=[
             {
                 "role": "user",
                 "content": prompt,
             }
         ],
         model="gpt-4o-mini",
     )

    response = chat_completion.choices[0].message.content
    response = response.replace("```json", "")
    response = response.replace("```", "")

    logger.info(f"Model response: {response}")
    cleaned = response.strip()
    if not cleaned:
        return https_fn.Response("Empty response from model", status=500)
    try:
        response_json = json.loads(cleaned)
    except json.JSONDecodeError:
        return https_fn.Response(f"Invalid JSON from model: {cleaned}", status=500)

    # Only extract and return weight, reps, and sets as requested
    weight = response_json.get("weight")
    reps = response_json.get("reps")
    sets = response_json.get("sets")
    change = response_json.get("change")

    return {
        "weight": weight,
        "reps": reps,
        "sets": sets,
        "change": change,
    }
