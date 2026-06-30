from pydantic import BaseModel
from firebase_functions import https_fn

from vocabulary import fuzzy_match, vocabulary_get_exercises
from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from llm_agents import lazy_agent
from usage_logger import track

FUNCTION_NAME = "exercise_resolve_name_v2"


class NameMatch(BaseModel):
    """LLM's interpretation of voice input.

    `matched_name` is the exact string from the recent_exercises list that the
    input plausibly matches, or None when there's no confident match.
    """
    matched_name: str | None = None


_SYSTEM_PROMPT = """\
You match voice input to one of a small list of recent exercise names.

Voice recognition often mishears exercise names. Common mistakes:
- "we dealt fly" → "rear delt fly"
- "let pull down" or "lap pull down" → "lat pull down"
- "by set curl" → "bicep curl"
- "try set extension" → "tricep extension"
- "leg press" stays "leg press"

Be flexible about word order. The same exercise can be spoken with words in
different order. For example, "Russian cable twists" and "cable Russian twists"
are the same exercise. When matching, treat any reordering of the same words
as a match.

CRITICAL — do NOT map across distinct exercises just because the names are
lexically close. Only match when every distinctive word in the input is
plausibly a mishearing of a word in the candidate (or is a near-synonym like
"barbell" vs unspecified). If the input contains a clearly different
anatomical or equipment word than the candidate, return matched_name=null.

Counter-examples (return matched_name=null):
- "calf extensions" with candidate "leg extensions" (calf ≠ leg)
- "front squat" with candidate "back squat" (front ≠ back)
- "incline bench press" with candidate "decline bench press"

Positive examples:
- "bench press" with candidate "barbell bench press" → "barbell bench press"
  (barbell is an unstated specifier; all input tokens present in candidate)
- "lat pull down" with candidate "lat pulldown" → "lat pulldown"

When you do match, set matched_name to the EXACT string from the recent
exercises list, preserving its case and language. Never translate or rephrase.
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=NameMatch,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_DEFAULT,
)


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def exercise_resolve_name_v2(req: https_fn.CallableRequest) -> dict:
    """Resolve an exercise name from voice input using vocab + LLM + fuzzy fallback."""
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No query parameter provided"
        )

    recent_exercises = req.data.get("recent_exercises", [])

    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # 1. Exact vocabulary match
    vocabulary_names = vocabulary_get_exercises()
    if query.lower() in map(str.lower, vocabulary_names):
        return {
            "name": query,
            "name_original": query,
            "matched": True,
            "source": "exact",
        }

    # 2. LLM match against recent exercises (if any)
    if recent_exercises:
        resolved_name = _llm_resolve_exercise_name(query, recent_exercises, preferred_language)
        if resolved_name:
            return {
                "name": resolved_name,
                "name_original": query,
                "matched": True,
                "source": "llm",
            }

    # 3. Fuzzy match against vocabulary
    fuzzy_result = fuzzy_match(query, vocabulary_names)
    if fuzzy_result:
        return {
            "name": fuzzy_result,
            "name_original": query,
            "matched": True,
            "source": "fuzzy",
        }

    return {
        "name": query,
        "name_original": query,
        "matched": False,
        "source": "none",
    }


def _llm_resolve_exercise_name(
    query: str,
    recent_exercises: list[str],
    preferred_language: str = "",
) -> str | None:
    """Use Claude to match voice input to one of `recent_exercises`."""
    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = (
            f"\n\nNote: the user's preferred language is {preferred_language}, "
            "but match against the recent exercises list in whatever language they appear. "
            "Do not translate exercise names."
        )

    user_prompt = (
        f"Recent exercises (candidates):\n{', '.join(recent_exercises)}\n\n"
        f"Voice input to match: \"{query}\""
        f"{language_instruction}"
    )

    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(user_prompt)
        t.record(result.usage())

    matched = result.output.matched_name
    if not matched:
        return None

    # Verify the LLM returned an actual entry from the list (case-insensitive).
    for exercise in recent_exercises:
        if exercise.lower() == matched.lower():
            return exercise

    return None
