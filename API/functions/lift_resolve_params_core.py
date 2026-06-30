"""Voice input → structured lift parameters via pydantic-ai.

The Pydantic output model defines the wire-contract field names directly
(camelCase, as iOS expects), so the handler can serialize without alias
gymnastics. pydantic-ai validates / coerces the model response against the
schema, eliminating the manual regex + _coerce_to_* helpers used previously.
"""
from __future__ import annotations

from pydantic import BaseModel

from llm_agents import lazy_agent
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from usage_logger import track

FUNCTION_NAME = "lift_resolve_params"


class LiftParams(BaseModel):
    """Structured lift extraction. Field names match the iOS wire contract."""
    exercise: str | None = None
    weight: float | None = None
    sets: int | None = None
    reps: int | None = None
    movementType: str | None = None
    isBodyweight: bool = False
    inputUnclear: bool = False


_SYSTEM_PROMPT = """\
You are extracting structured weightlifting parameters from voice transcripts.

Rules:
- Any value may be null when the input is ambiguous or missing.
- Remove plurals from exercise names. Do not omit words from the exercise name.
- Be flexible about word order — "Russian cable twists" and "cable Russian twists"
  refer to the same exercise. When matching to known or recent exercises, treat
  any reordering of the same words as a match.
- Convert any written-out numbers to numeric values
  (e.g., "one" → 1, "nine" → 9, "twenty" → 20, "forty five" → 45).
- weight, reps, and sets must be JSON numbers, never strings.
- movementType is one of "push", "pull", "legs", "core" (or null).

Bodyweight exercises:
- If the exercise is typically performed using only body weight (pull-up, push-up,
  dip, chin-up, sit-up, crunch, plank, burpee, lunge, bodyweight squat, muscle-up,
  hanging leg raise), set isBodyweight to true.
- For bodyweight exercises, weight should be null unless added weight is mentioned.
- If the user mentions added weight for a typically bodyweight exercise, set
  isBodyweight to false.

Multilingual input:
- Input may be in any language (English, Spanish, German, Japanese, etc.).
- Return the exercise name in the SAME language as the input. Do NOT translate.
- Preserve numeric values as-is.

Handling voice-input errors (Siri can be inaccurate):
1. Common misrecognitions to watch for (language-specific):
   English: "wraps" → "reps", "sets" → "sex/sits/set"
   Spanish: "repeticiones" might be garbled, "series" might be unclear
   German: "Wiederholungen" might be garbled, "Sätze" might be unclear
   Japanese: カタカナ pronunciation errors are common
   Numbers might be missing or unclear in any language.
2. When a number value (weight/reps/sets) is NOT clearly stated, return null.
   NEVER guess or infer numbers that aren't explicitly mentioned.
   Better to return null and re-prompt than to guess incorrectly.
3. Only extract values that are clearly and explicitly stated in the input.

Detecting badly garbled input — set inputUnclear=true when:
- The input contains nonsensical phrases that don't relate to weightlifting
  (e.g., "Play some squat of my Mexican 180 pounds").
- You cannot identify a plausible exercise name.
- Most of the input is unintelligible or incoherent.
Set inputUnclear=false when:
- The input is clearly about a weightlifting exercise, even if some parts are garbled.
- You can identify the exercise and at least some numeric values.
- Minor Siri misrecognitions you can confidently correct
  (e.g., "wraps" → "reps", "Let's pull down" → "lat pull down").

Examples:
"I did deadlift, 1 set of 10 at 225 pounds"
→ { weight: 225, sets: 1, reps: 10, exercise: "deadlift", movementType: "legs", isBodyweight: false, inputUnclear: false }

"2 sets of 10 at 300 pounds"
→ { weight: 300, sets: 2, reps: 10, exercise: null, movementType: null, isBodyweight: false, inputUnclear: false }

"Standing table pulled over one set of wraps at 60 pounds"
→ { weight: 60, sets: 1, reps: null, exercise: "cable pull over", movementType: "pull", isBodyweight: false, inputUnclear: false }
("wraps" likely → "reps" but no number stated, so reps is null. "table pulled over" → "cable pull over".)

"Press de banca, 2 series de 8 a 100 kilos" (Spanish)
→ { weight: 100, sets: 2, reps: 8, exercise: "press de banca", movementType: "push", isBodyweight: false, inputUnclear: false }

"Kreuzheben, 3 Sätze von 5 bei 150 Kilo" (German)
→ { weight: 150, sets: 3, reps: 5, exercise: "kreuzheben", movementType: "legs", isBodyweight: false, inputUnclear: false }

"ベンチプレス、2セット、10回、80キロ" (Japanese)
→ { weight: 80, sets: 2, reps: 10, exercise: "ベンチプレス", movementType: "push", isBodyweight: false, inputUnclear: false }

"Let's pull down, 2 sets of 10 at 300 pounds"
→ { weight: 300, sets: 2, reps: 10, exercise: "lat pull down", movementType: "pull", isBodyweight: false, inputUnclear: false }

"5 reps of barbell bench press"
→ { weight: null, sets: null, reps: 5, exercise: "barbell bench press", movementType: "push", isBodyweight: false, inputUnclear: false }

"10 pull-ups"
→ { weight: null, sets: 1, reps: 10, exercise: "pull-up", movementType: "pull", isBodyweight: true, inputUnclear: false }

"3 sets of 15 push-ups"
→ { weight: null, sets: 3, reps: 15, exercise: "push-up", movementType: "push", isBodyweight: true, inputUnclear: false }

"Weighted dips 3 sets of 8 at 45 pounds"
→ { weight: 45, sets: 3, reps: 8, exercise: "weighted dip", movementType: "push", isBodyweight: false, inputUnclear: false }
(Although dips are typically bodyweight, the user specified added weight.)

"Close grip cable row one set of nine reps at 158 pounds"
→ { weight: 158, sets: 1, reps: 9, exercise: "close grip cable row", movementType: "pull", isBodyweight: false, inputUnclear: false }

"Bench press at wraps"
→ { weight: null, sets: null, reps: null, exercise: "bench press", movementType: "push", isBodyweight: false, inputUnclear: false }
(Exercise is identifiable, so inputUnclear is false. "wraps" → "reps" but no number, so reps is null.)

"Play some squat of my Mexican 180 pounds"
→ { weight: 180, sets: null, reps: null, exercise: null, movementType: null, isBodyweight: false, inputUnclear: true }
(Too garbled to confidently identify the exercise.)
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=LiftParams,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_DEFAULT,
)


def resolve_lift_params(
    query: str,
    recent_exercises: list[str] | None = None,
) -> LiftParams:
    """Parse a voice input string into structured lift parameters.

    Returns a LiftParams pydantic model; the caller handles wire serialization.
    """
    user_prompt = _build_user_prompt(query, recent_exercises or [])
    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(user_prompt)
        t.record(result.usage())
    return result.output


def _build_user_prompt(query: str, recent_exercises: list[str]) -> str:
    if not recent_exercises:
        return f"Input: {query}"

    return f"""\
RECENT EXERCISES (prioritize matching to these names):
{", ".join(recent_exercises)}

When the voice input is ambiguous or unclear, try to match it to one of these
recent exercises. For example:
- "we dealt fly" should match "rear delt fly" if that's in the recent exercises
- "that hold down" should match "lat pull down" if that's what they recently did

DO NOT MAP across distinct exercises just because the names are lexically close.
Only remap to a recent exercise when every distinctive word in the input is
plausibly a mishearing of a word in the recent exercise. If the input contains
a clearly different anatomical / equipment word than any recent exercise, keep
the input verbatim — even if no recent exercise matches. Counter-example:
"calf extensions" must NOT be mapped to "leg extensions" — "calf" and "leg"
are different muscle groups. Return "calf extensions" as the exercise name in
that case.

Input: {query}
"""
