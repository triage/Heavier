from firebase_functions.params import StringParam
from openai import OpenAI
from firebase_functions import https_fn
from flask import Response

import json

from vocabulary import exercise_resolve_name

OPENAI_API_KEY = StringParam("OPENAI_API_KEY")

client = OpenAI(
    api_key=OPENAI_API_KEY.value,  # This is the default and can be omitted
)

@https_fn.on_call()
def exercise_goal(req: https_fn.CallableRequest) -> Response | dict[str, str | None]:
    """Parse a user's goal text into a structured JSON object using OpenAI.

    Returns fields: goal, targetWeight, reps, sets, exercise (resolved), movementType, timeframe
    """
    # Require the `lifts` parameter (must not be None)
    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        return https_fn.Response("Missing required 'lifts' parameter", status=400)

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
    if not isinstance(lifts, list) or any(not isinstance(l, dict) for l in lifts):
        return https_fn.Response("'lifts' must be an array of objects", status=400)

    # Include lifts in the prompt so the model can consider them when producing goals
    lifts_for_prompt = json.dumps(lifts, ensure_ascii=False)

    # If we have a lifts history, use the progressive-overload prompt to recommend a daily goal
    if lifts is not None:
        prompt = f"""
        Weightlifting
        Progressive overload
        Recommend my daily goal based on previous lifts
        Analyze and respond in JSON: {{ weight, reps, sets, exercise, change }}
        ---
        Example:
        =====
        [
          {{ weight: 200, sets: 3, reps: 7, exercise: "squat", date: "2025-11-25" }},
          {{ weight: 200, sets: 3, reps: 8, exercise: "squat", date: "2025-12-01" }},
          {{ weight: 205, sets: 3, reps: 8, exercise: "squat", date: "2025-12-04" }}
        ]
        =====
        Result: {{ weight: 210, sets: 3, reps: 8, change: "weight_increase" }}
        ---
        Input below:
        {lifts_for_prompt}
        """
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

    response_json = json.loads(response)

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
