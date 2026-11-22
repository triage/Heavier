from pydantic import BaseModel
from firebase_functions import https_fn

from vocabulary import fuzzy_match, vocabulary_get_exercises
from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from llm_agents import lazy_agent
from usage_logger import track
from utils import response_language_name
from name_corrections import NameCorrection, correction_for, parse_name_corrections, prompt_section
from siri_pool import language_key
from siri_pool_serving import POOLED_CORRECTION_SOURCE, SUPPRESSED_FIELD, client_supports_pooled, parse_suppressed, pooled_match

FUNCTION_NAME = "exercise_resolve_name_v2"


class NameMatch(BaseModel):
    """LLM's interpretation of voice input.

    `matched_name` is the exact string from the recent_exercises list that the
    input plausibly matches, or None / "NO_MATCH" when there's no confident
    match. The caller verifies it against the recent list before trusting it.
    """
    matched_name: str | None = None


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=NameMatch,
    max_tokens=MAX_TOKENS_DEFAULT,
)


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def exercise_resolve_name_v2(req: https_fn.CallableRequest) -> dict:
    """
    Resolve an exercise name from voice input using LLM with recent exercises context.

    Parameters:
        query: The voice input to resolve (e.g., "leg press", "we dealt fly")
        recent_exercises: Optional list of recent exercise names to prioritize matching
        name_corrections: Optional list of the user's learned Siri mishearings,
            `[{heard, exercise}]`. An exact heard name resolves straight to its
            exercise; the rest are shown to the LLM.

    Returns:
        dict with:
            - name: The resolved exercise name (or original if no match)
            - name_original: The original query
            - matched: Whether a match was found
            - source: "user_correction", "pooled_correction", "exact", "llm", "fuzzy", or "none"
            - pooledCorrection: `{heard, exercise}`, only when source is "pooled_correction"
    """
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No query parameter provided"
        )

    recent_exercises = req.data.get("recent_exercises", [])
    name_corrections = parse_name_corrections(req.data.get("name_corrections"))

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # The user recorded a specific exercise after Siri heard exactly this before.
    corrected = correction_for(query, name_corrections)
    if corrected:
        return {
            "name": corrected,
            "name_original": query,
            "matched": True,
            "source": "user_correction"
        }

    # Other users taught this exact mishearing and the owner approved it.
    pooled = pooled_match(
        query,
        lang=language_key(preferred_language),
        recent_exercises=recent_exercises,
        personal=name_corrections,
        suppressed=parse_suppressed(req.data.get(SUPPRESSED_FIELD)),
    ) if client_supports_pooled(req.data) else None
    if pooled:
        return {
            "name": pooled.exercise,
            "name_original": query,
            "matched": True,
            "source": POOLED_CORRECTION_SOURCE,
            "pooledCorrection": {"heard": pooled.heard, "exercise": pooled.exercise},
        }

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
    if recent_exercises or name_corrections:
        resolved_name = llm_resolve_exercise_name(
            query, recent_exercises, preferred_language, name_corrections
        )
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


def llm_resolve_exercise_name(
    query: str,
    recent_exercises: list[str],
    preferred_language: str = "",
    name_corrections: list[NameCorrection] | None = None,
) -> str | None:
    """
    Use Claude to interpret voice input and match to recent exercises.
    Returns the matched exercise name or None if no confident match.

    Exercises the user's corrections map to are candidates too, so a near-miss
    of a known mishearing ("drag curls") can still reach its exercise.
    """
    name_corrections = name_corrections or []
    candidates = list(recent_exercises)
    known = {c.casefold() for c in candidates}
    for correction in name_corrections:
        if correction.exercise.casefold() not in known:
            known.add(correction.exercise.casefold())
            candidates.append(correction.exercise)
    recent_list = ", ".join(candidates)

    # Add language instruction if preferred language is specified
    language_instruction = ""
    language_name = response_language_name(preferred_language)
    if language_name:
        language_instruction = f"""
NOTE: The user's preferred language is {language_name}, but you must ALWAYS respond with the exact exercise name from the recent exercises list in whatever language it appears in the list. Do not translate the exercise names.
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
{prompt_section(name_corrections)}
If the voice input clearly matches one of the recent exercises (accounting for mishearing), respond with ONLY the exact exercise name from the list.
If there's no confident match, respond with "NO_MATCH".

Your response (exercise name or NO_MATCH):"""

    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage)

    matched = result.output.matched_name
    if not matched or matched == "NO_MATCH":
        return None

    # Verify the LLM returned an actual entry from the list (case-insensitive).
    for exercise in candidates:
        if exercise.lower() == matched.lower():
            return exercise

    return None
