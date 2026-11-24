"""Voice input → structured lift parameters via pydantic-ai.

The Pydantic output model defines the wire-contract field names directly
(camelCase, as iOS expects). The prompt text is preserved verbatim from the
pre-migration code — pydantic-ai just adds a structured-output schema
addendum so the model returns validated JSON matching LiftParams.
"""
from __future__ import annotations

from typing import Literal

from pydantic import BaseModel, field_validator

from llm_agents import lazy_agent
from name_corrections import NameCorrection, prompt_section
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from usage_logger import track

FUNCTION_NAME = "lift_resolve_params"


# Language-neutral unit codes. Input can be in any language, so the model maps
# whatever unit word was spoken to one of these codes; the server never matches
# unit words itself.
WeightUnits = Literal["lb", "kg"]
_WEIGHT_UNIT_CODES: frozenset[str] = frozenset(("lb", "kg"))

# Longest exercise name accepted as the recently viewed exercise. Names are
# user-typed, so this only guards the prompt against oversized payloads.
MAX_VIEWED_EXERCISE_LENGTH = 100


def parse_recently_viewed(value: object) -> str | None:
    """The exercise the user last opened in the app, or None when absent or malformed."""
    if not isinstance(value, str):
        return None
    name = " ".join(value.split())
    if not name or len(name) > MAX_VIEWED_EXERCISE_LENGTH:
        return None
    return name


class LiftParams(BaseModel):
    """Structured lift extraction. Field names match the iOS wire contract."""
    exercise: str | None = None
    weight: float | None = None
    # The unit the user explicitly spoke for the weight ("lb" or "kg"), or None
    # when no unit was said. The client falls back to the user's unit setting
    # when this is None.
    weightUnits: WeightUnits | None = None
    sets: int | None = None
    reps: int | None = None
    movementType: str | None = None
    isBodyweight: bool = False
    inputUnclear: bool = False

    @field_validator("weightUnits", mode="before")
    @classmethod
    def _only_unit_codes(cls, value: object) -> str | None:
        """Anything other than a unit code counts as "no unit spoken", so a stray
        value can never flip the unit the client records in."""
        if not isinstance(value, str):
            return None
        code = value.strip().lower()
        return code if code in _WEIGHT_UNIT_CODES else None


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=LiftParams,
    max_tokens=MAX_TOKENS_DEFAULT,
)


def resolve_lift_params(
    query: str,
    recent_exercises: list[str] | None = None,
    name_corrections: list[NameCorrection] | None = None,
    recently_viewed_exercise: str | None = None,
) -> LiftParams:
    """Parse a voice input string into structured lift parameters.

    `recently_viewed_exercise` is the exercise the user opened in the app just
    before this request, if any (see `_recently_viewed_section`).
    """
    prompt = _build_prompt(
        query,
        recent_exercises or [],
        name_corrections or [],
        recently_viewed_exercise,
    )
    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage)
    return result.output


def _build_prompt(
    query: str,
    recent_exercises: list[str],
    name_corrections: list[NameCorrection] | None = None,
    recently_viewed_exercise: str | None = None,
) -> str:
    """Build the complete prompt for lift parameter extraction."""
    recent_context = ""
    if recent_exercises:
        recent_context = f"""
        IMPORTANT: The user has recently done these exercises (prioritize matching to these names):
        {", ".join(recent_exercises)}

        When the voice input is ambiguous or unclear, try to match it to one of these recent exercises.
        For example:
        - "we dealt fly" should match "rear delt fly" if that's in the recent exercises
        - "that hold down" should match "lat pull down" if that's what they recently did

        DO NOT MAP across distinct exercises just because the names are lexically close. Only remap
        to a recent exercise when every distinctive word in the input is plausibly a mishearing of a
        word in the recent exercise. If the input contains a clearly different anatomical / equipment
        word than any recent exercise, keep the input verbatim — even if no recent exercise matches.
        Counter-example: "calf extensions" must NOT be mapped to "leg extensions" — "calf" and "leg"
        are different muscle groups. Return "calf extensions" as the exercise name in that case.
        ---
        """

    return f"""
        Weightlifting
        Analyze and respond in JSON: {{ weight, weightUnits, reps, sets, exercise, isBodyweight, inputUnclear }}
        Return only JSON
        Any value could be null
        Remove plurals from the exercise name
        Do not omit words from the exercise itself — but quantities are never part of the exercise name. Numbers, units ("pounds", "lbs", "kilos", "kg"), the words "reps" and "sets", and the connecting words that attach them ("at", "of", "for", "x") all belong in weight/reps/sets, never in the name. Keeping every word of the exercise and keeping the quantities out of it are the same rule, not competing ones: never return the whole input as the exercise name.
        Be flexible about word order in exercise names — "Russian cable twists" and "cable Russian twists" refer to the same exercise. When matching to known or recent exercises, treat any reordering of the same words as a match.
        IMPORTANT - Written Numbers:
        Convert any written-out numbers to their numeric values (e.g., "one" → 1, "nine" → 9, "twenty" → 20, "forty five" → 45).
        Always return weight, reps, and sets as JSON numbers, NEVER as strings.
        Include exercise movement type "push" "pull" "legs" or "core"
        IMPORTANT - Bodyweight Exercises:
        If the exercise is typically performed using only body weight (e.g., pull-up, push-up, dip, chin-up, sit-up, crunch, plank, burpee, lunge, bodyweight squat, muscle-up, hanging leg raise), set "isBodyweight" to true.
        For bodyweight exercises, weight should be null unless the user explicitly mentions added weight.
        If the user mentions added weight for a typically bodyweight exercise, set isBodyweight to false.
        isBodyweight must be a JSON boolean (true/false), NEVER a string.
        IMPORTANT - Weight Units:
        Set "weightUnits" to the unit the user explicitly SAID for the weight. The unit can be spoken in ANY language, as a word or an abbreviation; always map it to one of these language-neutral codes:
        - "lb" for any word for pounds (e.g. "pounds", "libras", "Pfund", "livres", "ポンド", "фунтов")
        - "kg" for any word for kilograms (e.g. "kilograms", "kilos", "Kilo", "kilogrammes", "キロ", "公斤", "кг")
        - null when no unit is spoken (e.g. "at 135"). NEVER guess a unit from the language, the user's country, the exercise, or the size of the number.
        Return the weight exactly as spoken — NEVER convert between pounds and kilograms.
        weightUnits must be exactly "lb", "kg", or null.
        {recent_context}
        {prompt_section(name_corrections or [])}
        {_recently_viewed_section(recently_viewed_exercise)}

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
        Result: {{ weight: 225, weightUnits: "lb", sets: 1, reps: 10, exercise: "deadlift", movementType: "legs", isBodyweight: false, inputUnclear: false }}
        ---
        Example (English): "2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, weightUnits: "lb", sets: 2, reps: 10, exercise: null, isBodyweight: false }}
        ---
        Example (English - garbled): "Standing table pulled over one set of wraps at 60 pounds"
        Result: {{ weight: 60, weightUnits: "lb", sets: 1, reps: null, exercise: "cable pull over", movementType: "pull", isBodyweight: false }}
        Reasoning: "wraps" is likely "reps" but no number is stated, so reps is null. "table pulled over" is likely "cable pull over".
        ---
        Example (Spanish): "Press de banca, 2 series de 8 a 100 kilos"
        Result: {{ weight: 100, weightUnits: "kg", sets: 2, reps: 8, exercise: "press de banca", movementType: "push", isBodyweight: false }}
        Reasoning: Keep exercise name in Spanish. "series" means sets, "kilos" is the weight unit.
        ---
        Example (German): "Kreuzheben, 3 Sätze von 5 bei 150 Kilo"
        Result: {{ weight: 150, weightUnits: "kg", sets: 3, reps: 5, exercise: "kreuzheben", movementType: "legs", isBodyweight: false }}
        Reasoning: Keep exercise name in German. "Sätze" means sets, "Kilo" is the weight unit.
        ---
        Example (Japanese): "ベンチプレス、2セット、10回、80キロ"
        Result: {{ weight: 80, weightUnits: "kg", sets: 2, reps: 10, exercise: "ベンチプレス", movementType: "push", isBodyweight: false }}
        Reasoning: Keep exercise name in Japanese. "セット" means sets, "回" means reps, "キロ" is the weight unit.
        ---
        Example (English): "Let's pull down, 2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, weightUnits: "lb", sets: 2, reps: 10, exercise: "lat pull down", movementType: "pull", isBodyweight: false }}
        ---
        Example (English): "5 reps of barbell bench press"
        Result: {{ weight: null, weightUnits: null, sets: null, reps: 5, exercise: "barbell bench press", movementType: "push", isBodyweight: false }}
        ---
        Example (English - kilograms): "Squat 3 sets of 5 at 20 kilograms"
        Result: {{ weight: 20, weightUnits: "kg", sets: 3, reps: 5, exercise: "squat", movementType: "legs", isBodyweight: false }}
        Reasoning: The user explicitly said "kilograms", so weightUnits is "kg". The weight stays 20 — never convert it.
        ---
        Example (English - no units): "Bench press 3 sets of 8 at 135"
        Result: {{ weight: 135, weightUnits: null, sets: 3, reps: 8, exercise: "bench press", movementType: "push", isBodyweight: false }}
        Reasoning: No unit was spoken, so weightUnits is null. Do not assume pounds.
        ---
        Example (English - bodyweight): "10 pull-ups"
        Result: {{ weight: null, weightUnits: null, sets: null, reps: 10, exercise: "pull-up", movementType: "pull", isBodyweight: true }}
        Reasoning: Pull-ups are a bodyweight exercise. No weight was mentioned, so weight is null. No set count was stated either, so sets is null — one set is an inference, and the rules above forbid inferring numbers.
        ---
        Example (English - bodyweight): "3 sets of 15 push-ups"
        Result: {{ weight: null, weightUnits: null, sets: 3, reps: 15, exercise: "push-up", movementType: "push", isBodyweight: true }}
        Reasoning: Push-ups are a bodyweight exercise. No added weight mentioned.
        ---
        Example (English - bodyweight with added weight): "Weighted dips 3 sets of 8 at 45 pounds"
        Result: {{ weight: 45, weightUnits: "lb", sets: 3, reps: 8, exercise: "weighted dip", movementType: "push", isBodyweight: false }}
        Reasoning: Although dips are typically bodyweight, the user specified added weight, so isBodyweight is false.
        ---
        Example (English - written numbers): "Close grip cable row one set of nine reps at 158 pounds"
        Result: {{ weight: 158, weightUnits: "lb", sets: 1, reps: 9, exercise: "close grip cable row", movementType: "pull", isBodyweight: false }}
        Reasoning: "one" → 1, "nine" → 9. "cable roll" is likely "cable row". Always return numeric values, not strings.
        ---
        Example (English - garbled): "Bench press at wraps"
        Result: {{ weight: null, weightUnits: null, sets: null, reps: null, exercise: "bench press", movementType: "push", isBodyweight: false, inputUnclear: false }}
        Reasoning: "wraps" likely means "reps" but no number is mentioned, so reps is null. The exercise is still clearly identifiable, so inputUnclear is false.
        ---
        Example (English - badly garbled): "Play some squat of my Mexican 180 pounds"
        Result: {{ weight: 180, weightUnits: "lb", sets: null, reps: null, exercise: null, movementType: null, isBodyweight: false, inputUnclear: true }}
        Reasoning: "Play some" and "my Mexican" are clearly Siri transcription errors. The input is too garbled to confidently identify the exercise or parameters. The user likely said something like "free motion squat, one set of 10 reps at 180 pounds" but Siri mangled it beyond reliable parsing.
        =====
        {query}
        """


def _recently_viewed_section(exercise: str | None) -> str:
    """Prompt text about the exercise the user just opened in the app ("" if none).

    Users often retry Siri a few times, give up, open the exercise in the app to
    check their goal or last lift, then ask Siri again. The exercise they were
    just looking at is then the most likely one they mean.
    """
    if not exercise:
        return ""
    return f"""
        IMPORTANT - Exercise the user was just looking at:
        Moments before this request, the user had the exercise "{exercise}" open in the app (often to check their goal or their last lift after Siri misunderstood them).
        - If the exercise in the input is this exercise, or a plausible voice-recognition mishearing of it (allowing for plurals, word order, or garbled words), return "{exercise}" spelled exactly as shown.
        - The name and the input can be in any language or script; compare them as written and do not translate either.
        - If the input names no exercise at all, return exercise null. Do not fill it in from this hint.
        - Do not use it when the input names a clearly different exercise (a different muscle group, movement or piece of equipment); keep the input's exercise instead.
        Examples, when the user was just looking at "Lat Pulldown":
        - "that pull down 3 sets of 10 at 60" → exercise "Lat Pulldown"
        - "3 sets of 10 at 60" → exercise null
        - "leg press 3 sets of 10 at 60" → exercise "leg press"
        Example, when the user was just looking at "Press de banca inclinado":
        - "prensa de banca inclina 3 series de 8 a 40" → exercise "Press de banca inclinado"
        """
