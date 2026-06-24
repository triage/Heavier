from anthropic import Anthropic
from firebase_functions import https_fn

from vocabulary import exercise_resolve_name as vocabulary_resolve_name, fuzzy_match, vocabulary_get_exercises
from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def exercise_resolve_name_v2(req: https_fn.CallableRequest) -> dict:
    """
    Resolve an exercise name from voice input using LLM with recent exercises context.

    Parameters:
        query: The voice input to resolve (e.g., "leg press", "we dealt fly")
        recent_exercises: Optional list of recent exercise names to prioritize matching

    Returns:
        dict with:
            - name: The resolved exercise name (or original if no match)
            - name_original: The original query
            - matched: Whether a match was found
            - source: "exact", "llm", "fuzzy", or "none"
    """
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No query parameter provided"
        )

    recent_exercises = req.data.get("recent_exercises", [])

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # First try exact match against vocabulary
    vocabulary_names = vocabulary_get_exercises()
    if query.lower() in map(str.lower, vocabulary_names):
        return {
            "name": query,
            "name_original": query,
            "matched": True,
            "source": "exact"
        }

    # If we have recent exercises, use LLM to interpret voice input
    if recent_exercises:
        resolved_name = llm_resolve_exercise_name(query, recent_exercises, preferred_language)
        if resolved_name:
            return {
                "name": resolved_name,
                "name_original": query,
                "matched": True,
                "source": "llm"
            }

    # Fall back to fuzzy matching against vocabulary
    fuzzy_result = fuzzy_match(query, vocabulary_names)
    if fuzzy_result:
        return {
            "name": fuzzy_result,
            "name_original": query,
            "matched": True,
            "source": "fuzzy"
        }

    # No match found
    return {
        "name": query,
        "name_original": query,
        "matched": False,
        "source": "none"
    }


def llm_resolve_exercise_name(query: str, recent_exercises: list[str], preferred_language: str = "") -> str | None:
    """
    Use Claude to interpret voice input and match to recent exercises.
    Returns the matched exercise name or None if no confident match.
    """
    recent_list = ", ".join(recent_exercises)

    # Add language instruction if preferred language is specified
    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = f"""
NOTE: The user's preferred language is {preferred_language}, but you must ALWAYS respond with the exact exercise name from the recent exercises list in whatever language it appears in the list. Do not translate the exercise names.
"""

    prompt = f"""You are helping match voice input to exercise names in a weightlifting app.

The user's recent exercises are:
{recent_list}

The voice input to match is: "{query}"

Voice recognition often mishears exercise names. Common mistakes:
- "we dealt fly" → "rear delt fly"
- "let pull down" or "lap pull down" → "lat pull down"
- "by set curl" → "bicep curl"
- "try set extension" → "tricep extension"
- "leg press" stays "leg press"

IMPORTANT: Be flexible about word order. The same exercise can be spoken with words in different order.
For example, "Russian cable twists" and "cable Russian twists" are the same exercise.
When matching, treat any reordering of the same words as a match.

CRITICAL — do NOT map across distinct exercises just because the names are lexically close.
Only match when every distinctive word in the input is plausibly a mishearing of a word in the
candidate (or is a near-synonym like "barbell" vs unspecified). If the input contains a clearly
different anatomical or equipment word than the candidate, return NO_MATCH.
Counter-examples (respond NO_MATCH for each):
- "calf extensions" with candidate "leg extensions" → NO_MATCH (calf ≠ leg)
- "front squat" with candidate "back squat" → NO_MATCH (front ≠ back)
- "incline bench press" with candidate "decline bench press" → NO_MATCH
Positive examples (these ARE matches):
- "bench press" with candidate "barbell bench press" → "barbell bench press" (barbell is an
  unstated specifier, all input tokens present in candidate)
- "lat pull down" with candidate "lat pulldown" → "lat pulldown"
{language_instruction}
If the voice input clearly matches one of the recent exercises (accounting for mishearing), respond with ONLY the exact exercise name from the list.
If there's no confident match, respond with "NO_MATCH".

Your response (exercise name or NO_MATCH):"""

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

    response = message.content[0].text.strip()

    if response == "NO_MATCH" or not response:
        return None

    # Verify the response is actually in the recent exercises list (case-insensitive)
    for exercise in recent_exercises:
        if exercise.lower() == response.lower():
            return exercise

    return None
