"""
Core logic for lift parameter resolution from voice input.
Extracted from Firebase function for testability.
"""

from anthropic import Anthropic
import json
import re


def resolve_lift_params(
    query: str,
    client: Anthropic,
    model: str,
    max_tokens: int,
    recent_exercises: list[str] | None = None,
    possible_matches: list[str] | None = None,
) -> dict:
    """
    Parse a voice input string into structured lift parameters using an LLM.

    Args:
        query: The voice input text (e.g., "one set of nine reps at 158 pounds")
        client: Anthropic client instance
        model: Model identifier to use (e.g., claude-haiku-4-5-20251001)
        max_tokens: Maximum tokens for response
        recent_exercises: Optional list of recently performed exercise names for context
        possible_matches: Optional list of exercises from the user's database that
            contain words from the query — strong candidates for the intended exercise

    Returns:
        Dict with keys: exercise (str|None), weight (number|None),
        sets (number|None), reps (number|None), movementType (str|None),
        isBodyweight (bool)

    Raises:
        ValueError: If the model returns empty or invalid JSON
    """
    prompt = _build_prompt(query, recent_exercises or [], possible_matches or [])

    message = client.messages.create(
        model=model,
        max_tokens=max_tokens,
        messages=[{"role": "user", "content": prompt}],
    )

    response = message.content[0].text
    return _parse_response(response)


def _build_prompt(query: str, recent_exercises: list[str], possible_matches: list[str] | None = None) -> str:
    """Build the complete prompt for lift parameter extraction."""
    possible_matches_context = ""
    if possible_matches:
        possible_matches_context = f"""
        HIGHEST PRIORITY: The user's exercise database contains these exercises whose names share words with the voice input. These are the most likely intended exercises — prefer matching to one of these over any other interpretation:
        {", ".join(possible_matches)}
        ---
        """

    recent_context = ""
    if recent_exercises:
        recent_context = f"""
        IMPORTANT: The user has recently done these exercises (prioritize matching to these names):
        {", ".join(recent_exercises)}

        When the voice input is ambiguous or unclear, try to match it to one of these recent exercises.
        For example:
        - "we dealt fly" should match "rear delt fly" if that's in the recent exercises
        - "that hold down" should match "lat pull down" if that's what they recently did
        ---
        """

    return f"""
        Weightlifting
        Analyze and respond in JSON: {{ weight, reps, sets, exercise, isBodyweight, inputUnclear }}
        Return only JSON
        Any value could be null
        Remove plurals from the exercise name
        Do not omit words from the exercise name
        Be flexible about word order in exercise names — "Russian cable twists" and "cable Russian twists" refer to the same exercise. When matching to known or recent exercises, treat any reordering of the same words as a match.
        {possible_matches_context}
        IMPORTANT - Written Numbers:
        Convert any written-out numbers to their numeric values (e.g., "one" → 1, "nine" → 9, "twenty" → 20, "forty five" → 45).
        Always return weight, reps, and sets as JSON numbers, NEVER as strings.
        Include exercise movement type "push" "pull" "legs" or "core"
        IMPORTANT - Bodyweight Exercises:
        If the exercise is typically performed using only body weight (e.g., pull-up, push-up, dip, chin-up, sit-up, crunch, plank, burpee, lunge, bodyweight squat, muscle-up, hanging leg raise), set "isBodyweight" to true.
        For bodyweight exercises, weight should be null unless the user explicitly mentions added weight.
        If the user mentions added weight for a typically bodyweight exercise, set isBodyweight to false.
        isBodyweight must be a JSON boolean (true/false), NEVER a string.
        {recent_context}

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

        IMPORTANT - Detecting Badly Garbled Input:
        Set "inputUnclear" to true when the voice input is so badly garbled that you cannot confidently identify what the user meant. Indicators of badly garbled input:
        - The input contains nonsensical words or phrases that don't relate to weightlifting (e.g., "Play some squat of my Mexican 180 pounds" — "Play some" and "my Mexican" are clearly Siri errors)
        - You cannot identify a plausible exercise name from the input
        - Most of the input is unintelligible or incoherent
        - The input reads more like a random sentence than a workout description

        Set "inputUnclear" to false (the default) when:
        - The input is clearly about a weightlifting exercise, even if some parts are garbled
        - You can identify the exercise and at least some numeric values
        - Minor Siri misrecognitions that you can confidently correct (e.g., "wraps" → "reps", "Let's pull down" → "lat pull down")

        inputUnclear must be a JSON boolean (true/false), NEVER a string.
        ---
        Example (English): "I did deadlift, 1 set of 10 at 225 pounds"
        Result: {{ weight: 225, sets: 1, reps: 10, exercise: "deadlift", movementType: "legs", isBodyweight: false, inputUnclear: false }}
        ---
        Example (English): "2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, sets: 2, reps: 10, exercise: null, isBodyweight: false }}
        ---
        Example (English - garbled): "Standing table pulled over one set of wraps at 60 pounds"
        Result: {{ weight: 60, sets: 1, reps: null, exercise: "cable pull over", movementType: "pull", isBodyweight: false }}
        Reasoning: "wraps" is likely "reps" but no number is stated, so reps is null. "table pulled over" is likely "cable pull over".
        ---
        Example (Spanish): "Press de banca, 2 series de 8 a 100 kilos"
        Result: {{ weight: 100, sets: 2, reps: 8, exercise: "press de banca", movementType: "push", isBodyweight: false }}
        Reasoning: Keep exercise name in Spanish. "series" means sets, "kilos" is the weight unit.
        ---
        Example (German): "Kreuzheben, 3 Sätze von 5 bei 150 Kilo"
        Result: {{ weight: 150, sets: 3, reps: 5, exercise: "kreuzheben", movementType: "legs", isBodyweight: false }}
        Reasoning: Keep exercise name in German. "Sätze" means sets, "Kilo" is the weight unit.
        ---
        Example (Japanese): "ベンチプレス、2セット、10回、80キロ"
        Result: {{ weight: 80, sets: 2, reps: 10, exercise: "ベンチプレス", movementType: "push", isBodyweight: false }}
        Reasoning: Keep exercise name in Japanese. "セット" means sets, "回" means reps, "キロ" is the weight unit.
        ---
        Example (English): "Let's pull down, 2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, sets: 2, reps: 10, exercise: "lat pull down", movementType: "pull", isBodyweight: false }}
        ---
        Example (English): "5 reps of barbell bench press"
        Result: {{ weight: null, sets: null, reps: 5, exercise: "barbell bench press", movementType: "push", isBodyweight: false }}
        ---
        Example (English - bodyweight): "10 pull-ups"
        Result: {{ weight: null, sets: 1, reps: 10, exercise: "pull-up", movementType: "pull", isBodyweight: true }}
        Reasoning: Pull-ups are a bodyweight exercise. No weight was mentioned, so weight is null.
        ---
        Example (English - bodyweight): "3 sets of 15 push-ups"
        Result: {{ weight: null, sets: 3, reps: 15, exercise: "push-up", movementType: "push", isBodyweight: true }}
        Reasoning: Push-ups are a bodyweight exercise. No added weight mentioned.
        ---
        Example (English - bodyweight with added weight): "Weighted dips 3 sets of 8 at 45 pounds"
        Result: {{ weight: 45, sets: 3, reps: 8, exercise: "weighted dip", movementType: "push", isBodyweight: false }}
        Reasoning: Although dips are typically bodyweight, the user specified added weight, so isBodyweight is false.
        ---
        Example (English - written numbers): "Close grip cable row one set of nine reps at 158 pounds"
        Result: {{ weight: 158, sets: 1, reps: 9, exercise: "close grip cable row", movementType: "pull", isBodyweight: false }}
        Reasoning: "one" → 1, "nine" → 9. "cable roll" is likely "cable row". Always return numeric values, not strings.
        ---
        Example (English - garbled): "Bench press at wraps"
        Result: {{ weight: null, sets: null, reps: null, exercise: "bench press", movementType: "push", isBodyweight: false, inputUnclear: false }}
        Reasoning: "wraps" likely means "reps" but no number is mentioned, so reps is null. The exercise is still clearly identifiable, so inputUnclear is false.
        ---
        Example (English - badly garbled): "Play some squat of my Mexican 180 pounds"
        Result: {{ weight: 180, sets: null, reps: null, exercise: null, movementType: null, isBodyweight: false, inputUnclear: true }}
        Reasoning: "Play some" and "my Mexican" are clearly Siri transcription errors. The input is too garbled to confidently identify the exercise or parameters. The user likely said something like "free motion squat, one set of 10 reps at 180 pounds" but Siri mangled it beyond reliable parsing.
        =====
        {query}
        """


def _parse_response(response: str) -> dict:
    """Parse and validate the model response into structured lift parameters."""
    # Strip markdown code blocks if present
    cleaned = response.replace("```json", "").replace("```", "").strip()

    if not cleaned:
        raise ValueError("Empty response from model")

    # Try to extract JSON object if there's extra text after it
    # Look for a JSON object (starts with { and ends with })
    json_match = re.search(r'\{.*\}', cleaned, re.DOTALL)
    if json_match:
        cleaned = json_match.group(0)

    try:
        result = json.loads(cleaned)
    except json.JSONDecodeError as e:
        raise ValueError(f"Invalid JSON from model: {cleaned}") from e

    # Coerce numeric fields to proper types in case the LLM returned strings
    result["weight"] = _coerce_to_number(result.get("weight"))
    result["sets"] = _coerce_to_int(result.get("sets"))
    result["reps"] = _coerce_to_int(result.get("reps"))
    result["isBodyweight"] = _coerce_to_bool(result.get("isBodyweight"))
    result["inputUnclear"] = _coerce_to_bool(result.get("inputUnclear"))

    return result


def _coerce_to_number(value) -> int | float | None:
    """Coerce a value to a number, returning None if not possible."""
    if value is None:
        return None
    if isinstance(value, (int, float)):
        return value
    if isinstance(value, str):
        try:
            return int(value)
        except ValueError:
            pass
        try:
            return float(value)
        except ValueError:
            pass
    return None


def _coerce_to_bool(value) -> bool:
    """Coerce a value to a bool, defaulting to False."""
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.lower() in ("true", "1", "yes")
    return False


def _coerce_to_int(value) -> int | None:
    """Coerce a value to an int, returning None if not possible."""
    if value is None:
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value)
    if isinstance(value, str):
        try:
            return int(value)
        except ValueError:
            pass
        try:
            return int(float(value))
        except ValueError:
            pass
    return None
