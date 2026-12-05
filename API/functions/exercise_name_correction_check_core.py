"""Decide which failed Siri attempts were mishearings of the exercise the user recorded.

The app calls this after the user confirms a Siri-recorded lift, sending the
exercise name that finally worked plus up to five attempts from the previous
five minutes that did not. It also calls it when Siri failed and the user then
recorded the lift by hand in the app (`recorded_via` "app"), or opened the
exercise in the app without recording one ("app_viewed"): fail, fail, then
find it themselves is the same retry streak, ended a different way. The
failed attempts can be Siri lookups as well as recordings. For each attempt the answer is whether the name Siri
heard was a speech-recognition mishearing of that exercise ("drag curl" for
"leg curl"), as opposed to an unrelated retry: the user changing exercise,
fixing the weight, or giving up on a different lift. Attempts judged yes become
corrections the app stores and sends with later Siri requests.

A wrong "yes" is sticky (it remaps a name on every later request) while a
wrong "no" costs one more retry, so the rules here lean to "no":

- Rules applied in code, before any model call: an attempt whose heard name is
  the recorded exercise, or that matched an exercise the user has lifts for,
  is never a correction. Remapping a name the user really lifts would hijack
  that exercise.
- The model is asked only about the rest, and a yes needs
  `Constants.MISHEARING_THRESHOLD`.

Jev answers each attempt as one yes/no question. Claude Haiku is the fallback
when Jev fails, judging the remaining attempts in a single call.
"""
from __future__ import annotations

import json
from enum import Enum
from typing import Any

from pydantic import BaseModel, Field

import jev_client
from error_logging import log_exception
from llm_agents import lazy_agent
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from usage_logger import track
from utils import unwrap_protobuf_wrappers

FUNCTION_NAME = "exercise_name_correction_check"


class Constants:
    # Most attempts judged per request. The app sends at most this many; extra
    # ones are ignored so a misbehaving client can't fan out model calls.
    MAX_ATTEMPTS = 5
    # Longest name accepted. Exercise names are a few words.
    MAX_NAME_LENGTH = 100
    # Jev's probability that an attempt is a mishearing must reach this to
    # count: "more likely yes than no". Chosen from the integration cases
    # (Nov 2026, jev-latest): different exercises scored 0.08-0.31 (highest
    # "calf extension" for "leg extension"), mishearings 0.59-0.95 (lowest
    # "drag curl" for "leg curl", a real exercise name in its own right; the
    # rest >= 0.83). 0.5 sits in that gap with margin on both sides; recheck
    # those numbers, for every `recorded_via` value, before moving it or
    # pinning a new Jev model. "drag curl" is the case that falls below it
    # first, as it did with `app` when the instructions told Jev not to
    # assume the attempt was for the recorded exercise.
    MISHEARING_THRESHOLD = 0.5


class RecordedVia(str, Enum):
    """How the lift that ended the failed attempts was recorded (the app's `recorded_via`)."""

    # A later Siri attempt worked.
    SIRI = "siri"
    # The user gave up on Siri and recorded it by hand in the app. They may also
    # have switched to a different exercise, so this is weaker evidence.
    APP = "app"
    # The user gave up on Siri and opened the exercise in the app without
    # recording a lift. Weaker still: they may only have been looking around.
    APP_VIEWED = "app_viewed"


class Attempt(BaseModel):
    """One failed Siri attempt as the app reports it."""

    heard_name: str
    # Lifts recorded for the exercise this attempt matched; 0 when it matched
    # nothing or an exercise the user has never lifted.
    lift_count: int = 0
    # How long before the successful recording this attempt happened.
    seconds_before: float | None = None


class AttemptJudgement(BaseModel):
    heard_name: str
    is_mishearing: bool
    # Jev's probability that this was a mishearing. None when the Claude
    # fallback judged it (it answers yes/no only) or when it was ruled out in
    # code. Kept for the pooled-mishearing review; not part of the response.
    score: float | None = None


class RequestError(ValueError):
    """The request is malformed; the message is safe to return to the client."""


def _clean_name(value: Any, field: str) -> str:
    if not isinstance(value, str) or not " ".join(value.split()):
        raise RequestError(f"{field} must be a non-empty string")
    name = " ".join(value.split())
    if len(name) > Constants.MAX_NAME_LENGTH:
        raise RequestError(f"{field} is longer than {Constants.MAX_NAME_LENGTH} characters")
    return name


def _unwrap_number(value: Any) -> Any:
    """The number inside a protobuf wrapper, else `value` unchanged.

    The iOS Firebase SDK sends a Swift `Int` as
    `{"@type": "type.googleapis.com/google.protobuf.Int64Value", "value": "3"}`,
    and the Python SDK passes that through as-is. Only the numeric fields are
    unwrapped: names stay strings even when they look like numbers.
    """
    if isinstance(value, dict) and "@type" in value and "value" in value:
        return unwrap_protobuf_wrappers(value)
    return value


def _recorded_via(value: Any) -> RecordedVia:
    """The `recorded_via` code; Siri when absent (apps from before it existed)."""
    if value is None:
        return RecordedVia.SIRI
    try:
        return RecordedVia(value)
    except ValueError:
        raise RequestError(f"recorded_via must be one of {[v.value for v in RecordedVia]}") from None


def parse_request(data: Any) -> tuple[str, list[Attempt], RecordedVia]:
    """Validate the callable's payload into the recorded name, its attempts and how it was recorded."""
    if not isinstance(data, dict):
        raise RequestError("request must be an object")
    exercise_name = _clean_name(data.get("exercise_name"), "exercise_name")
    recorded_via = _recorded_via(data.get("recorded_via"))

    raw_attempts = data.get("attempts")
    if not isinstance(raw_attempts, list):
        raise RequestError("attempts must be a list")

    attempts: list[Attempt] = []
    for raw in raw_attempts[: Constants.MAX_ATTEMPTS]:
        if not isinstance(raw, dict):
            raise RequestError("each attempt must be an object")
        lift_count = _unwrap_number(raw.get("lift_count", 0))
        if isinstance(lift_count, bool) or not isinstance(lift_count, int) or lift_count < 0:
            raise RequestError("lift_count must be a non-negative integer")
        seconds_before = _unwrap_number(raw.get("seconds_before"))
        if seconds_before is not None and (
            isinstance(seconds_before, bool) or not isinstance(seconds_before, (int, float))
        ):
            raise RequestError("seconds_before must be a number")
        attempts.append(Attempt(
            heard_name=_clean_name(raw.get("heard_name"), "heard_name"),
            lift_count=lift_count,
            seconds_before=seconds_before,
        ))
    return exercise_name, attempts, recorded_via


def _ruled_out_in_code(exercise_name: str, attempt: Attempt) -> bool:
    """Attempts that can never become a correction, whatever a model would say."""
    return attempt.lift_count > 0 or attempt.heard_name.casefold() == exercise_name.casefold()


def judge_attempts(
    exercise_name: str,
    attempts: list[Attempt],
    recorded_via: RecordedVia = RecordedVia.SIRI,
) -> list[AttemptJudgement]:
    """One judgement per attempt, in the order given."""
    candidates = [a for a in attempts if not _ruled_out_in_code(exercise_name, a)]
    verdicts: dict[int, bool] = {}
    scores: dict[int, float] = {}
    if candidates:
        try:
            for attempt in candidates:
                scores[id(attempt)] = jev_mishearing_probability(exercise_name, attempt, recorded_via)
            verdicts = {key: score >= Constants.MISHEARING_THRESHOLD for key, score in scores.items()}
        except Exception as e:  # noqa: BLE001 — any Jev failure falls back to Claude
            log_exception(
                FUNCTION_NAME,
                e,
                message=f"{FUNCTION_NAME}: Jev failed; falling back to Claude",
                severity="WARNING",
            )
            claude = _judge_with_claude(exercise_name, candidates, recorded_via)
            verdicts = {id(a): v for a, v in zip(candidates, claude)}
            scores = {}

    return [
        AttemptJudgement(
            heard_name=a.heard_name,
            is_mishearing=verdicts.get(id(a), False),
            score=scores.get(id(a)),
        )
        for a in attempts
    ]


# --- Jev ---------------------------------------------------------------------

# Shared framing for the Jev question. The question itself is the field
# description below; this explains the material it judges.
_JEV_INSTRUCTIONS = "\n".join([
    "A user speaks weightlifting exercises to Siri, which transcribes them; the transcription is sometimes wrong.",
    "`recorded_exercise` is the exercise the user finally recorded.",
    "`heard_name` is what Siri transcribed on an attempt that failed shortly before; "
    "`seconds_before` is how long before the recording it happened.",
    "`recorded_via` is how `recorded_exercise` was recorded: `siri` when a later Siri attempt worked, "
    "`app` when the user gave up on Siri and recorded it by hand in the app, "
    "`app_viewed` when the user gave up on Siri and opened it in the app without recording a lift "
    "(the failed attempt may have been asking Siri to look it up rather than record it).",
    "`times_user_recorded_heard_name` is how often this user has ever recorded `heard_name`: "
    "they have never done it, then recorded `recorded_exercise` shortly after.",
    "With `app` or `app_viewed` the user may also have changed their mind and turned to a different exercise; "
    "that shows as a `heard_name` whose distinguishing words sound clearly different. Otherwise judge `app` and "
    "`app_viewed` by sound exactly as `siri`: a `heard_name` that sounds like `recorded_exercise` spoken aloud "
    "is still a mishearing.",
    "Names can be in any language or script (e.g. \"leg curl\", \"Beinbeuger\", \"レッグカール\", \"сгибание ног\").",
    "Judge by sound: Siri often turns what was said into a different phrase, sometimes one that is itself "
    "a real exercise name (\"leg curl\" heard as \"drag curl\"). If `heard_name` sounds like "
    "`recorded_exercise` spoken aloud in that language, it is a mishearing even when it is a real exercise.",
    "It is not a mishearing when the distinguishing words sound clearly different, e.g. another muscle or "
    "movement (\"bicep curl\" vs \"leg curl\", \"front squat\" vs \"back squat\"): "
    "then the user asked for a different exercise.",
])


class JevMishearing(BaseModel):
    """Whether one failed attempt was Siri mishearing the recorded exercise."""

    # A float bounded to 0..1 is asked as a yes/no and answered with Jev's
    # probability of yes.
    is_mishearing: float = Field(
        ge=0,
        le=1,
        description=(
            "Is `heard_name` most likely Siri mis-transcribing the user saying "
            "`recorded_exercise`, rather than the user asking for a different exercise?"
        ),
    )


_JEV_AGENT = jev_client.lazy_jev_agent(
    name=FUNCTION_NAME,
    output_type=JevMishearing,
    instructions=_JEV_INSTRUCTIONS,
)


def jev_mishearing_probability(
    exercise_name: str,
    attempt: Attempt,
    recorded_via: RecordedVia = RecordedVia.SIRI,
) -> float:
    """Jev's probability (0..1) that `attempt` was a mishearing of `exercise_name`."""
    prompt = json.dumps({
        "recorded_exercise": exercise_name,
        "recorded_via": recorded_via.value,
        "heard_name": attempt.heard_name,
        "seconds_before": attempt.seconds_before,
        # Always 0 here: attempts that matched an exercise with lifts are ruled
        # out in code. Stated so Jev weighs it.
        "times_user_recorded_heard_name": attempt.lift_count,
    }, ensure_ascii=False)
    result = jev_client.run(FUNCTION_NAME, _JEV_AGENT(), prompt)
    return result.output.is_mishearing


# --- Claude fallback -----------------------------------------------------------


class ClaudeJudgements(BaseModel):
    """One boolean per attempt, in the order the attempts were listed."""

    is_mishearing: list[bool] = Field(default_factory=list)


_CLAUDE_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=ClaudeJudgements,
    max_tokens=MAX_TOKENS_DEFAULT,
)


_CLAUDE_HOW_RECORDED = {
    RecordedVia.SIRI: "The user has never recorded any of these attempted names, and retried with Siri within seconds.",
    RecordedVia.APP: (
        "The user has never recorded any of these attempted names. Siri never worked: the user gave up and "
        "recorded the exercise by hand in the app, so they may also have switched to a different exercise. "
        "Judge by sound alone."
    ),
    RecordedVia.APP_VIEWED: (
        "The user has never recorded any of these attempted names. Siri never worked: the user gave up and "
        "opened the exercise in the app without recording a lift, so they may also have switched to a different "
        "exercise. Judge by sound alone."
    ),
}


def _claude_prompt(exercise_name: str, attempts: list[Attempt], recorded_via: RecordedVia = RecordedVia.SIRI) -> str:
    listed = "\n".join(
        f"{i + 1}. {json.dumps(a.heard_name, ensure_ascii=False)}"
        for i, a in enumerate(attempts)
    )
    return f"""A user speaks weightlifting exercises to Siri, which transcribes them and sometimes gets them wrong.
The user finally recorded this exercise: {json.dumps(exercise_name, ensure_ascii=False)}
Shortly before, these attempts failed. Each is what Siri transcribed:
{listed}

{_CLAUDE_HOW_RECORDED[recorded_via]}

For each attempt, answer true if it is most likely Siri mis-transcribing the user saying the recorded exercise:
judge by sound. Siri often turns what was said into a different phrase, sometimes one that is itself a real exercise
name, so an attempt that sounds like the recorded exercise spoken aloud is a mishearing even if it is a real exercise.
Answer false when the distinguishing words sound clearly different (another muscle or movement), or if you are unsure.
Names can be in any language or script; judge them in their own language and do not translate them.

Examples:
- recorded "leg curl", heard "drag curl" → true
- recorded "lat pulldown", heard "let pull down" → true
- recorded "Kreuzheben", heard "Kreuz heben" → true
- recorded "レッグカール", heard "レッグカーブ" → true
- recorded "leg curl", heard "bicep curl" → false ("bicep" sounds nothing like "leg")
- recorded "front squat", heard "back squat" → false
- recorded "leg extension", heard "calf extension" → false ("calf" sounds nothing like "leg")
- recorded "press de banca", heard "sentadilla" → false (different exercise)

Return is_mishearing as a list with exactly {len(attempts)} booleans, in the order listed."""


def _judge_with_claude(
    exercise_name: str,
    attempts: list[Attempt],
    recorded_via: RecordedVia = RecordedVia.SIRI,
) -> list[bool]:
    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _CLAUDE_AGENT().run_sync(_claude_prompt(exercise_name, attempts, recorded_via))
        t.record(result.usage)
    verdicts = result.output.is_mishearing
    if len(verdicts) != len(attempts):
        # Can't tell which answer belongs to which attempt: learn nothing.
        return [False] * len(attempts)
    return verdicts
