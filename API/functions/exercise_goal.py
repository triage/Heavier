from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_DEFAULT
import re

@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def exercise_goal(req: https_fn.CallableRequest) -> dict[str, str | None]:
    """Parse a user's goal text into a structured JSON object using Anthropic.

    Returns fields: goal, targetWeight, reps, sets, exercise (resolved), movementType, timeframe
    """

    logger.info(f"starting")

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    # Require the `lifts` parameter (must not be None)
    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )

    # Optional `goal` parameter (hypertrophy, strength, or endurance)
    goal = req.data.get("goal", "hypertrophy")

    logger.info(f"lifts: {lifts_raw}")

    lifts = None
    # If the client sends a JSON string, parse it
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

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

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
        # Add goal-specific guidance
        goal_guidance = ""
        if goal == "hypertrophy":
            goal_guidance = """
        USER'S GOAL: Hypertrophy (Muscle Growth)
        - Rep range: 6-12 reps per set
        - Set range: 3-5 sets per exercise (do not exceed 5 sets)
        - Prioritize moderate weight with moderate to high reps
        - Focus on progressive overload while maintaining this rep range
        - When increasing weight, ensure reps stay in the 6-12 range
        - If already at 5 sets, increase weight or decrease reps/sets instead
        """
        elif goal == "strength":
            goal_guidance = """
        USER'S GOAL: Strength (Maximum Weight)
        - Rep range: 1-6 reps per set
        - Set range: 3-6 sets per exercise (do not exceed 6 sets)
        - Prioritize heavy weight with lower reps
        - Focus on progressive overload by increasing weight
        - Lower rep ranges are preferred for strength development
        - If already at 6 sets, increase weight or decrease reps/sets instead
        """
        elif goal == "endurance":
            goal_guidance = """
        USER'S GOAL: Endurance (High Reps)
        - Rep range: 12+ reps per set
        - Set range: 2-4 sets per exercise (do not exceed 4 sets)
        - Prioritize higher reps with lighter to moderate weight
        - Focus on maintaining or increasing reps while keeping weight moderate
        - Volume (total reps) is more important than heavy weight
        - If already at 4 sets, increase weight or decrease reps/sets instead
        """

        # Add language instruction if preferred language is specified
        language_instruction = ""
        if preferred_language and preferred_language.lower() != 'en':
            language_instruction = f"""
        IMPORTANT: The 'reason' field must be in {preferred_language}, not English.
        """

        prompt = f"""
        You are a JSON generator
        Weightlifting
        Progressive overload
        Recommend my daily goal based on previous lifts
        {goal_guidance}
        {language_instruction}
        EXERCISE-SPECIFIC REP RANGE GUIDANCE:
        Some exercises benefit from higher rep ranges that exceed the typical bounds above. Consider recommending higher reps for:
        - Isolation exercises with lighter loads (e.g., lateral raises, flyes, curls)
        - Constant tension movements, especially cable exercises (e.g., cable crossovers, tricep pushdowns)
        - Exercises targeting smaller muscle groups (e.g., rear delts, forearms)
        - Muscles with higher slow-twitch fiber composition that respond better to higher reps (e.g., calves, postural muscles like lower back and abs)
        For these exercise types, it is acceptable to recommend reps well above the goal's typical range (e.g., 15-25+ reps for hypertrophy on calf raises or lateral raises).

        Suggestion: Either increase weight or reps
        Suggestion: When you increase weight, you probably decrease reps
        Suggestion: Respect rep ranges based on the user's goal, but adjust for exercise type as noted above
        Suggestion: If a lifter decreases in reps over sets, goal should be to do identical sets
        Suggestion: Respect the set ranges specified in the user's goal above
        Suggestion: Identify warmup sets and ignore them
        Input: recent lifts, bucketed by date
        Analyze and respond with today's goal in JSON: {{ weight, reps, sets, change, reason }}
        The 'reason' field should be a brief (1-sentence) explanation of why you're recommending this goal (e.g., increasing weight, decreasing weight, or trying a failed goal again).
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
        Example output: {{ weight: 200, sets: 3, reps: 7, change: "maintain", reason: "Failed last attempt at 3 sets of 10 -> repeat." }}
        ---
        Input below:
        {lifts_for_prompt}
        """

        logger.info(f"prompt: {prompt}")
    else:
        # If lifts is None, return an error (require lifts to be provided).
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' data"
        )


    message = client.messages.create(
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_DEFAULT,
        messages=[
            {
                "role": "user",
                "content": prompt,
            }
        ]
    )

    response = message.content[0].text
    response = response.replace("```json", "")
    response = response.replace("```", "")

    logger.info(f"Model response: {response}")

    # Strip markdown code blocks if present
    cleaned = response.replace("```json", "").replace("```", "").strip()

    if not cleaned:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )

    # Try to extract JSON object if there's extra text after it
    # Look for a JSON object (starts with { and ends with })
    json_match = re.search(r'\{.*\}', cleaned, re.DOTALL)
    if json_match:
        cleaned = json_match.group(0)

    try:
        response_json = json.loads(cleaned)
    except json.JSONDecodeError:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=f"Invalid JSON from model: {cleaned}"
        )

    # Only extract and return weight, reps, and sets as requested
    weight = response_json.get("weight")
    reps = response_json.get("reps")
    sets = response_json.get("sets")
    change = response_json.get("change")
    reason = response_json.get("reason")

    return {
        "weight": weight,
        "reps": reps,
        "sets": sets,
        "change": change,
        "reason": reason,
    }
