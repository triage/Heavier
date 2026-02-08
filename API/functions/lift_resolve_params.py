from anthropic import Anthropic
from firebase_functions import https_fn

import json

from vocabulary import exercise_resolve_name

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT

@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def lift_resolve_params(req: https_fn.CallableRequest) -> dict[str, str | None]:
    """Take the text parameter passed to this HTTP endpoint and insert it into
    a new document in the 'messages' collection."""

    # Grab the text parameter.
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No text parameter provided"
        )

    # Get optional recent exercises for better name recognition
    recent_exercises = req.data.get("recent_exercises", [])

    # Build recent exercises context for the prompt
    recent_context = ""
    if recent_exercises:
        recent_context = f"""
        IMPORTANT: The user has recently done these exercises (prioritize matching to these names):
        {", ".join(recent_exercises)}

        When the voice input is ambiguous or unclear, try to match it to one of these recent exercises.
        Be FLEXIBLE with word order - the same exercise can be said with words in different order.
        For example:
        - "we dealt fly" should match "rear delt fly" if that's in the recent exercises
        - "that hold down" should match "lat pull down" if that's what they recently did
        - "Russian cable twists" should match "cable Russian twists" if that's in the recent exercises
        - "cable twists Russian" should match "cable Russian twists" if that's in the recent exercises
        ---
        """

    prompt = f"""
        Weightlifting
        Analyze and respond in JSON: {{ weight, reps, sets, exercise }}
        Any value could be null
        Remove plurals from the exercise name
        Do not omit words from the exercise name
        Include exercise movement type "push" "pull" "legs" or "core"
        {recent_context}

        IMPORTANT - Exercise Name Word Order:
        Be flexible with word order when interpreting exercise names. The same exercise can be
        spoken with words in different sequences. All of these refer to the same exercise:
        - "cable Russian twists" = "Russian cable twists" = "twists Russian cable"
        - "dumbbell chest press" = "chest press dumbbell" = "press dumbbell chest"
        Match to the most likely known exercise regardless of word order.

        IMPORTANT - Multilingual Input:
        The input can be in ANY language (English, Spanish, German, Japanese, etc.).
        - Parse the input in whatever language it's provided
        - Return the exercise name in the SAME language as the input (DO NOT translate)
        - Preserve the numeric values as-is

        IMPORTANT - Handling Voice Input Errors:
        This input comes from voice recognition (Siri) which can be inaccurate. Apply these rules:

        1. Common misrecognitions to watch for (language-specific):
           English: "wraps" → "reps", "sets" → "sex/sits/set"
           Spanish: "repeticiones" might be garbled, "series" might be unclear
           German: "Wiederholungen" might be garbled, "Sätze" might be unclear
           Japanese: カタカナ pronunciation errors are common
           Numbers might be missing or unclear in any language

        2. When to return null:
           - If a number value (weight/reps/sets) is NOT clearly stated or is ambiguous, return null for that value
           - NEVER guess or infer numbers that aren't explicitly mentioned
           - If you see text like "wraps" but no clear number before it, return null for reps
           - Better to return null and re-prompt than to guess incorrectly

        3. Only extract values that are clearly and explicitly stated in the input
        ---
        Example (English): "I did deadlift, 1 set of 10 at 225 pounds"
        Result: {{ weight: 225, sets: 1, reps: 10, exercise: "deadlift", movementType: "legs" }}
        ---
        Example (English): "2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, sets: 2, reps: 10, exercise: null }}
        ---
        Example (English - garbled): "Standing table pulled over one set of wraps at 60 pounds"
        Result: {{ weight: 60, sets: 1, reps: null, exercise: "cable pull over", movementType: "pull" }}
        Reasoning: "wraps" is likely "reps" but no number is stated, so reps is null. "table pulled over" is likely "cable pull over".
        ---
        Example (Spanish): "Press de banca, 2 series de 8 a 100 kilos"
        Result: {{ weight: 100, sets: 2, reps: 8, exercise: "press de banca", movementType: "push" }}
        Reasoning: Keep exercise name in Spanish. "series" means sets, "kilos" is the weight unit.
        ---
        Example (German): "Kreuzheben, 3 Sätze von 5 bei 150 Kilo"
        Result: {{ weight: 150, sets: 3, reps: 5, exercise: "kreuzheben", movementType: "legs" }}
        Reasoning: Keep exercise name in German. "Sätze" means sets, "Kilo" is the weight unit.
        ---
        Example (Japanese): "ベンチプレス、2セット、10回、80キロ"
        Result: {{ weight: 80, sets: 2, reps: 10, exercise: "ベンチプレス", movementType: "push" }}
        Reasoning: Keep exercise name in Japanese. "セット" means sets, "回" means reps, "キロ" is the weight unit.
        ---
        Example (English): "Let's pull down, 2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, sets: 2, reps: 10, exercise: "lat pull down", movementType: "pull" }}
        ---
        Example (English): "5 reps of barbell bench press"
        Result: {{ weight: null, sets: null, reps: 5, exercise: "barbell bench press", movementType: "push" }}
        ---
        Example (English): "10 pull-ups"
        Result: {{ weight: null, sets: 1, reps: 10, exercise: "pull-up", movementType: "pull" }}
        ---
        Example (English - garbled): "Bench press at wraps"
        Result: {{ weight: null, sets: null, reps: null, exercise: "bench press", movementType: "push" }}
        Reasoning: "wraps" likely means "reps" but no number is mentioned, so reps is null.
        ---
        Example (English - word order): "Russian cable twists, 3 sets of 12"
        Result: {{ weight: null, sets: 3, reps: 12, exercise: "cable Russian twists", movementType: "core" }}
        Reasoning: "Russian cable twists" and "cable Russian twists" are the same exercise. Match flexibly regardless of word order.
        =====
        {query}
        """

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    message = client.messages.create(
        model=CLAUDE_HAIKU_MODEL,
        max_tokens=MAX_TOKENS_DEFAULT,
        messages=[
            {
                "role": "user",
                "content": prompt,
            }
        ]
    )

    # Get the response from the message
    response = message.content[0].text

    # Replace the word ```json with ""
    response = response.replace("```json", "")
    # Replace the word ``` with ""
    response = response.replace("```", "")
    # Defensive: ensure we actually received something the model returned
    cleaned = response.strip()

    if not cleaned:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )
    try:
        response_json = json.loads(cleaned)
    except json.JSONDecodeError:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=f"Invalid JSON from model: {cleaned}"
        )

    exercise_name: str | None = response_json["exercise"]
    weight = response_json.get("weight")
    sets = response_json.get("sets")
    reps = response_json.get("reps")

    # Resolve the exercise name
    exercise_name_original = exercise_name
    if exercise_name:
        # Skip resolution if LLM already matched to a recent exercise (exact match)
        if exercise_name in recent_exercises:
            # LLM found exact match in recent exercises, use it as-is
            pass
        else:
            # Resolve against full vocabulary
            exercise_name = exercise_resolve_name(exercise_name) or exercise_name

    # return the json response of the exercise name, weight, sets, and reps
    return {
        "name": exercise_name,
        "name_original": exercise_name_original,
        "weight": weight,
        "sets": sets,
        "reps": reps,
    }

