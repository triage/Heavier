"""Recommend movement types for today's workout based on recent training history."""
from __future__ import annotations

import json
from datetime import date, datetime
from enum import Enum
from typing import Any, Literal, Optional

from pydantic import BaseModel, Field
from pydantic_ai import UseEnumMemberDocstrings

import jev_client
from error_logging import log_exception
from feature_flags import use_jev
from llm_agents import lazy_agent
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from usage_logger import track

FUNCTION_NAME = "movement_type_recommendation"

MovementType = Literal["push", "pull", "legs", "core"]

MOVEMENT_TYPES: tuple[str, ...] = ("push", "pull", "legs", "core")


# Types that can anchor a workout. Core is seldom trained alone, so it is only
# ever added alongside one of these (or used as a last resort).
PRIMARY_MOVEMENT_TYPES: tuple[str, ...] = ("push", "pull", "legs")
CORE_MOVEMENT_TYPE = "core"


class Constants:
    # A movement type is suitable today when Jev's probability that it is
    # appropriate to train (recovered, not ruled out by the user's notes) is at
    # least this. 0.5 is "more likely yes than no" — the natural cut for a
    # calibrated yes/no. Starting point; tune against the integration cases.
    SUITABLE_THRESHOLD = 0.5
    # Longest user note forwarded to the model. Matches what the Claude prompt
    # has always accepted.
    USER_NOTES_MAX_CHARS = 200
    # A primary type (push/pull/legs) counts as trained on a day only when its
    # share of that day's primary volume (sets, or lifts from older app
    # versions) is strictly above this. 4 push + 1 pull gives pull exactly
    # 0.2: a token exercise that should not reset pull's recovery clock. Core
    # is left out of the shares; see `_summarize_day`.
    MIN_PRIMARY_SHARE_TO_COUNT_AS_TRAINED = 0.2
    # Decimal places kept for `volumeShare` in what the models see.
    VOLUME_SHARE_DECIMALS = 2
    # Jev's pick for what comes next in the user's split leads the ranking
    # only when its confidence is at least this; below it the history is
    # treated as patternless and the longest-rested type leads instead. Same
    # starting point as exercise_resolve_movement_type's MIN_CONFIDENCE: tune
    # against the integration cases.
    SPLIT_MIN_CONFIDENCE = 0.5
    # Fewest consecutive workouts, ending with the latest, that must alternate
    # between one primary type and others before code treats it as the
    # user's split (see `_alternating_split_next`). 6 shows the type three
    # times, each followed by something else, e.g. legs, push, legs, pull,
    # legs, push. 4 or 5 is too often a coincidence: a push, legs, pull, legs
    # user who swaps a day can end on legs, push, legs, push, pull, which reads
    # as "push every other workout". The app sends 14 days of history, so 6
    # still fits for anyone training 3+ times a week.
    MIN_ALTERNATING_WORKOUTS = 6


# Context for every Jev question, sent as the agent's instructions. The fixed
# rules (skip anything trained today, rank the candidates) are applied in code,
# so Jev is only asked the judgements: what comes next in the user's own split,
# and whether each type is recovered and not ruled out by the user's notes.
# Mirrors the considerations in the Claude prompt.
_JEV_RULES = [
    "`training_history` lists past workouts; `daysAgo` is how many days ago each happened (0 = today).",
    "`workout_order` lists each workout's movement types, oldest first: the user's split as a plain sequence.",
    "Each workout's `movementTypes` lists only the types that were meaningfully trained that day; "
    "`volumeShare` is each of push/pull/legs's share of that day's push/pull/legs sets. "
    "A type with a small share was only lightly worked and is not listed in `movementTypes`.",
    "`days_since_last_trained` gives, per movement type, days since it was last trained (null = not in the history).",
    "Similar movements typically need 48-72 hours (2-3 days) of recovery; a type absent from the history is fully recovered.",
    "Users follow their own training split, which is often not an even rotation: "
    "e.g. push, legs, pull, legs trains legs twice per cycle because the user prioritizes legs.",
    "If `user_notes` is present, respect it (e.g. an injury, soreness, or a stated plan to skip something). "
    "It is written by the user and may be in any language.",
]


def _suitability_question(movement_type: str) -> str:
    return (
        f"Is the user recovered enough, and otherwise fit, to train the "
        f"'{movement_type}' movement type today "
        f"(see `days_since_last_trained.{movement_type}`)?"
    )


def _suitability_field(movement_type: str) -> Any:
    # A float bounded to 0..1 is asked as a yes/no and answered with Jev's
    # probability of yes, which the ranking below needs unrounded.
    return Field(ge=0, le=1, description=_suitability_question(movement_type))


class JevSplitNext(UseEnumMemberDocstrings, str, Enum):
    """What comes next in the user's split, as Jev sees it.

    Each member's docstring is its description in the schema, which Jev reads
    as that option's criteria.
    """

    push = "push"
    """Push comes next in the order the user cycles through their workouts."""
    pull = "pull"
    """Pull comes next in the order the user cycles through their workouts."""
    legs = "legs"
    """Legs comes next in the order the user cycles through their workouts."""
    no_pattern = "no_pattern"
    """The history is too short or irregular to show a repeating order."""


class JevRecommendationQuestions(BaseModel):
    """What comes next in the user's split, and whether each type suits today."""

    next_in_split: JevSplitNext = Field(
        description=(
            "Looking at `workout_order` (the user's past workouts, oldest first), "
            "which primary movement type comes next in their own "
            "repeating split? Ignore recovery and the user's notes for this question."
        ),
    )
    push: float = _suitability_field("push")
    pull: float = _suitability_field("pull")
    legs: float = _suitability_field("legs")
    core: float = _suitability_field("core")


class MovementRecommendation(BaseModel):
    """Recommended movement types for today's workout.

    The model fills the fields in order, so `split_order` and `next_in_split`
    come first: stating the user's pattern before choosing keeps Haiku from
    answering on a hunch. Only `movement_types` is returned to the app.
    """
    split_order: str = Field(
        default="",
        description=(
            "The user's repeating order of primary types read from Workout Order, "
            "e.g. 'push, legs, pull, legs', or 'none' if there is no clear pattern. "
            "Fixed codes only, no prose."
        ),
    )
    next_in_split: Literal["push", "pull", "legs", "none"] = Field(
        default="none",
        description="The primary type that comes next in split_order, or 'none' if there is no clear pattern.",
    )
    movement_types: list[MovementType] = Field(default_factory=list)


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=MovementRecommendation,
    max_tokens=MAX_TOKENS_DEFAULT,
)

_JEV_AGENT = jev_client.lazy_jev_agent(
    name=FUNCTION_NAME,
    output_type=JevRecommendationQuestions,
    instructions="\n".join(_JEV_RULES),
)


def get_movement_type_recommendation(
    training_split: list[dict],
    user_notes: Optional[str] = None,
    today: Optional[date] = None,
) -> list[str]:
    """Return a list of recommended movement types for today.

    Uses Jev when the `jev` flag is on, falling back to Claude on any Jev
    failure.
    """
    if today is None:
        today = date.today()

    transformed_training_split = _transform_to_day_index(training_split, today)

    if use_jev():
        try:
            return _recommend_with_jev(transformed_training_split, user_notes)
        except Exception as e:  # noqa: BLE001 — any Jev failure falls back to Claude
            log_exception(
                FUNCTION_NAME,
                e,
                message=f"{FUNCTION_NAME}: Jev failed; falling back to Claude",
                severity="WARNING",
            )

    return _recommend_with_claude(transformed_training_split, user_notes)


def _days_since_last_trained(transformed_training_split: list[dict]) -> dict[str, Optional[int]]:
    """Days since each movement type was last trained; None when absent from the history."""
    days: dict[str, Optional[int]] = {movement_type: None for movement_type in MOVEMENT_TYPES}
    for entry in transformed_training_split:
        for movement_type in entry["movementTypes"]:
            if movement_type not in days:
                continue
            previous = days[movement_type]
            if previous is None or entry["daysAgo"] < previous:
                days[movement_type] = entry["daysAgo"]
    return days


def _total_volume(transformed_training_split: list[dict]) -> dict[str, int]:
    """Volume per movement type across the history, light days included."""
    totals = {movement_type: 0 for movement_type in MOVEMENT_TYPES}
    for entry in transformed_training_split:
        for movement_type, count in entry.get("volumeCounts", {}).items():
            totals[movement_type] += count
    return totals


def _trained_today(days: Optional[int]) -> bool:
    """Whether a type was trained today.

    `daysAgo` is the server's UTC date minus the client's local workout date,
    so a user ahead of UTC can log a workout dated "tomorrow" (daysAgo < 0).
    That still means today for them.
    """
    return days is not None and days <= 0


def _rest_rank_key(days: Optional[int]) -> float:
    """Sort key putting the longest-rested type first; never-trained ranks above all."""
    return float("inf") if days is None else float(days)


def _recommend_with_jev(transformed_training_split: list[dict], user_notes: Optional[str]) -> list[str]:
    """Rank movement types in code from Jev's judgements of split and suitability.

    - A type trained today is never recommended.
    - When the code detects an alternating split (`_alternating_split_next`),
      or failing that Jev confidently reads a repeating split from the
      history, the suitable primary type (push/pull/legs) likeliest to come
      next in it anchors the workout, so an uneven split (e.g. push, legs,
      pull, legs) isn't pushed back into an even rotation. Otherwise the
      longest-rested suitable primary type does.
    - Core is added alongside it when Jev judges core suitable too.
    - When Jev judges nothing suitable, the type Jev scored highest (a
      primary type if any remains) is returned anyway, so the app always gets
      a recommendation without overriding what the user's notes ruled out.
    """
    days_since = _days_since_last_trained(transformed_training_split)
    state = {
        "training_history": _history_for_model(transformed_training_split),
        "workout_order": _workout_order(transformed_training_split),
        "days_since_last_trained": days_since,
        "user_notes": _sanitize_user_notes(user_notes),
    }
    result = jev_client.run(FUNCTION_NAME, _JEV_AGENT(), json.dumps(state, ensure_ascii=False))
    probabilities: dict[str, float] = {
        movement_type: getattr(result.output, movement_type) for movement_type in MOVEMENT_TYPES
    }
    split_next = _split_next_probabilities(result)
    # A split the code detects leads; Jev's read of the split still orders the
    # rest, and covers patterns the code doesn't recognise.
    detected_next = _alternating_split_next(transformed_training_split)

    def suitable(movement_type: str) -> bool:
        return probabilities[movement_type] >= Constants.SUITABLE_THRESHOLD

    not_trained_today = [
        movement_type
        for movement_type in MOVEMENT_TYPES
        if not _trained_today(days_since[movement_type])
    ]
    volume = _total_volume(transformed_training_split)
    # Longest-rested first; between equally rested types, the one with less
    # recent volume first (rather than whichever MOVEMENT_TYPES lists first).
    by_rest = sorted(
        not_trained_today,
        key=lambda movement_type: (
            _rest_rank_key(days_since[movement_type]),
            -volume[movement_type],
        ),
        reverse=True,
    )

    # When the split is clear, likeliest-next first; the sort is stable, so
    # rest still breaks ties.
    by_preference = sorted(
        by_rest,
        key=lambda t: (t == detected_next, split_next.get(t, 0.0)),
        reverse=True,
    )

    primary = next(
        (t for t in by_preference if t in PRIMARY_MOVEMENT_TYPES and suitable(t)),
        None,
    )
    if primary is None:
        # Nothing judged suitable: recommend the least-unsuitable option.
        # Ranking by Jev's score (not by rest) keeps a type the user's notes
        # ruled out from winning just because it has rested longest. Primary
        # types are preferred so core isn't recommended alone; ties go to the
        # longest-rested. Every type is a candidate if all were trained today.
        candidates = (
            [t for t in by_rest if t in PRIMARY_MOVEMENT_TYPES]
            or by_rest
            or list(MOVEMENT_TYPES)
        )
        return [max(candidates, key=lambda t: probabilities[t])]

    recommended = [primary]
    if CORE_MOVEMENT_TYPE in not_trained_today and suitable(CORE_MOVEMENT_TYPE):
        recommended.append(CORE_MOVEMENT_TYPE)
    return recommended


def _split_next_probabilities(result: Any) -> dict[str, float]:
    """Jev's probability that each primary type comes next in the user's split.

    Empty when Jev sees no clear split (it picked `no_pattern`, or isn't
    confident in its pick), so ranking falls back to rest alone.
    """
    if result.output.next_in_split == JevSplitNext.no_pattern:
        return {}
    if jev_client.confidence(result, "next_in_split") < Constants.SPLIT_MIN_CONFIDENCE:
        return {}
    distribution = jev_client.probabilities(result, "next_in_split")
    return {t: distribution.get(t, 0.0) for t in PRIMARY_MOVEMENT_TYPES}


def _recommend_with_claude(transformed_training_split: list[dict], user_notes: Optional[str]) -> list[str]:
    """The original Haiku recommendation path."""
    training_split_for_prompt = json.dumps(
        _history_for_model(transformed_training_split), ensure_ascii=False, indent=2
    )
    recency_summary = _compute_recency_summary(transformed_training_split)
    workout_order = " → ".join(
        "+".join(types) for types in _workout_order(transformed_training_split)
    ) or "No workouts yet."
    next_in_split = _alternating_split_next(transformed_training_split) or "not detected"
    user_notes_section = _build_user_notes_section(user_notes)

    prompt = _build_prompt(
        training_split_for_prompt, recency_summary, user_notes_section, workout_order, next_in_split
    )

    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage)

    return list(result.output.movement_types)


def _build_prompt(
    training_split_json: str,
    recency_summary: str,
    user_notes_section: str,
    workout_order: str,
    next_in_split: str,
) -> str:
    """Build the complete prompt for the model.

    `next_in_split` is the primary type the code found comes next in the
    user's split, or "not detected".
    """
    return f"""

    You are a strength coach and workout planner.
    This is a weightlifting app focused on progressive overload.

    You will receive a Historical Training Split showing workouts in chronological order.
    Each entry includes:
    - dayIndex: Relative position (0 = oldest workout in history, higher = more recent)
    - daysAgo: How many days ago this workout occurred (0 = today, 1 = yesterday, etc.)
    - movementTypes: The movement types meaningfully trained in that workout
    - volumeShare: Each of push/pull/legs's share of that workout's push/pull/legs sets

    A type with a small share (e.g. one pull exercise in an otherwise push workout)
    was only lightly worked: it is left out of movementTypes and does not need recovery.
    Example: {{ daysAgo: 2, movementTypes: ["push"], volumeShare: {{ "push": 0.8, "pull": 0.2 }} }}
    is a push day; pull was not really trained.

    Analyze the training history and determine what the user should train today.
    Possible values: "push", "pull", "legs", "core"

    HOW TO DECIDE (in this order):
    1. Never recommend a movement type trained today (daysAgo 0).
    2. If the User Context below states a goal, plan, injury or soreness, follow it.
    3. If Next in Split (below) names a type, it has already been worked out from
       Workout Order: that type comes next in the user's split, so use it as
       next_in_split. Otherwise, work out the user's own training split from
       Workout Order: the order they cycle through movement types and how often
       each one comes up. Splits are
       often not an even rotation. A user who prioritizes legs may run
       push, legs, pull, legs, training legs twice per cycle. Recommend what comes
       next in THEIR pattern. Do not override their pattern just because another
       type has rested longer.
    4. Check recovery for that choice. Similar movements typically need 48-72 hours
       (2-3 days); a type trained 1 day ago is usually not recovered. If the
       next type in their pattern is not recovered, pick the next one in the
       pattern that is. Recovery applies to "core" too: do not add core the day
       after it was trained.
    5. Only when the history is too short or irregular to show a pattern, prefer
       the type trained longest ago. A type absent from the history is fully
       recovered and safe to recommend.

    Recommend the focus of ONE workout: normally a single primary type (push, pull
    or legs), plus "core" when it fits. "core" is seldom trained by itself and is
    usually paired with another type. Combine primary types (e.g. push and pull)
    only when the user's own history shows them trained together on the same day.
    Do not add other types just because they are also recovered.

    Example 1 (no clear pattern yet, so the longest-rested recovered type wins):
    [
            {{ dayIndex: 0, daysAgo: 5, movementTypes: ["legs"] }},
            {{ dayIndex: 1, daysAgo: 3, movementTypes: ["pull"] }},
            {{ dayIndex: 2, daysAgo: 1, movementTypes: ["push", "core"] }}
    ]
    Workout Order: legs → pull → push+core
    Next in Split: not detected
    Output: split_order "none", next_in_split "none", movement_types ["legs"]
    Reasoning: push was trained yesterday and is not recovered; legs has rested longer than pull.

    Example 2 (a legs-priority split: push, legs, pull, legs):
    [
            {{ dayIndex: 0, daysAgo: 8, movementTypes: ["push"] }},
            {{ dayIndex: 1, daysAgo: 7, movementTypes: ["legs"] }},
            {{ dayIndex: 2, daysAgo: 6, movementTypes: ["pull", "core"] }},
            {{ dayIndex: 3, daysAgo: 5, movementTypes: ["legs"] }},
            {{ dayIndex: 4, daysAgo: 4, movementTypes: ["push"] }},
            {{ dayIndex: 5, daysAgo: 3, movementTypes: ["legs"] }},
            {{ dayIndex: 6, daysAgo: 2, movementTypes: ["pull", "core"] }}
    ]
    Workout Order: push → legs → pull+core → legs → push → legs → pull+core
    Next in Split: legs
    Output: split_order "push, legs, pull, legs", next_in_split "legs", movement_types ["legs"]
    Reasoning: the user alternates legs with push or pull, so legs comes next and it
    has had 3 days of rest. push has rested longer (4 days), but recommending it would
    break the user's split.

    First fill split_order and next_in_split, then movement_types: the movement
    types recommended for today, e.g. ["legs"] or ["pull", "core"].
{user_notes_section}
Workout Order (oldest → newest; "+" joins types trained the same day):
{workout_order}

Next in Split: {next_in_split}

Historical Training Split:
{training_split_json}

{recency_summary}
"""


def _workout_order(transformed_training_split: list[dict]) -> list[list[str]]:
    """Each day's trained types, oldest first: the split laid out as a plain sequence.

    The full history is nested JSON keyed by `dayIndex`; reading a split's
    order out of it is error-prone for both models, so it is given directly.
    """
    return [list(entry["movementTypes"]) for entry in transformed_training_split]


def _alternating_split_next(transformed_training_split: list[dict]) -> Optional[str]:
    """The primary type that comes next when the user trains it every other workout.

    Covers splits like push, legs, pull, legs ("[push|pull], legs"), where a
    prioritized type is trained twice per cycle. Neither model reliably reads
    that from the history: both tend to treat it as an even rotation and pick
    whichever type rested longest. So it is detected here, from fixed codes.

    Each workout is reduced to its primary types (core is an add-on and
    core-only workouts are skipped). If the second-latest workout was a
    single type X, the latest didn't include X, and the most recent
    `Constants.MIN_ALTERNATING_WORKOUTS` or more workouts alternate X / not-X, X comes
    next. Returns None otherwise, including when the latest workout was X
    itself: then the next is one of the others, and ranking by rest already
    picks the one done longest ago.
    """
    workouts = [
        frozenset(t for t in entry["movementTypes"] if t in PRIMARY_MOVEMENT_TYPES)
        for entry in transformed_training_split
    ]
    workouts = [w for w in workouts if w]
    if len(workouts) < Constants.MIN_ALTERNATING_WORKOUTS:
        return None

    anchor = workouts[-2]
    if len(anchor) != 1 or anchor & workouts[-1]:
        return None

    # Walk back from the latest workout while the alternation holds: the
    # latest and every other one before it lack the anchor, the ones between
    # are exactly the anchor.
    alternating = 0
    for steps_back, workout in enumerate(reversed(workouts)):
        is_anchor_slot = steps_back % 2 == 1
        fits = workout == anchor if is_anchor_slot else not anchor & workout
        if not fits:
            break
        alternating += 1

    if alternating < Constants.MIN_ALTERNATING_WORKOUTS:
        return None
    (next_type,) = anchor
    return next_type


def _compute_recency_summary(transformed: list[dict]) -> str:
    most_recent: dict[str, tuple[int, int]] = {}
    for entry in transformed:
        for mt in entry["movementTypes"]:
            if mt not in most_recent or entry["dayIndex"] > most_recent[mt][0]:
                most_recent[mt] = (entry["dayIndex"], entry["daysAgo"])

    if not most_recent:
        return "No training history available."

    sorted_items = sorted(most_recent.items(), key=lambda x: x[1][1])

    lines = ["Most recent training per movement type:"]
    for mt, (idx, days) in sorted_items:
        day_str = "day" if days == 1 else "days"
        lines.append(f"  - {mt}: {days} {day_str} ago (dayIndex {idx})")

    return "\n".join(lines)


def _transform_to_day_index(training_split: list[dict], today: date) -> list[dict]:
    """Turn the app's per-date lift lists into summarized, oldest-first days.

    Days with nothing recognisable (e.g. only "unknown" lifts) are dropped.
    """
    parsed = []
    for entry in training_split:
        if "date" in entry:
            try:
                workout_date = datetime.strptime(entry["date"], "%Y-%m-%d").date()
            except ValueError:
                continue
            summary = _summarize_day(
                entry.get("movementTypes", []),
                entry.get("setsByMovementType"),
            )
            if summary["movementTypes"]:
                parsed.append({"date": workout_date, **summary})

    parsed.sort(key=lambda x: x["date"])

    transformed = []
    for idx, entry in enumerate(parsed):
        transformed.append({
            "dayIndex": idx,
            "daysAgo": (today - entry["date"]).days,
            "movementTypes": entry["movementTypes"],
            "volumeShare": entry["volumeShare"],
            "volumeCounts": entry["volumeCounts"],
        })
    return transformed


def _history_for_model(transformed_training_split: list[dict]) -> list[dict]:
    """The summarized history without `volumeCounts`, which only the code ranking uses."""
    return [
        {key: value for key, value in entry.items() if key != "volumeCounts"}
        for entry in transformed_training_split
    ]


def _volume_counts(
    movement_types: list[str],
    sets_by_movement_type: Optional[dict],
) -> dict[str, int]:
    """Volume per movement type for one day.

    Newer app versions send `setsByMovementType` (sets logged per type), which
    measures volume better than one entry per logged lift. Older versions send
    only `movementTypes`, one entry per lift, so lifts are counted instead.
    Unknown types and invalid set counts are ignored.
    """
    counts = {movement_type: 0 for movement_type in MOVEMENT_TYPES}
    if isinstance(sets_by_movement_type, dict):
        for movement_type, sets in sets_by_movement_type.items():
            if (
                movement_type in counts
                and isinstance(sets, (int, float))
                and not isinstance(sets, bool)
                and sets > 0
            ):
                counts[movement_type] += int(sets)
        if any(counts.values()):
            return counts

    for movement_type in movement_types:
        if movement_type in counts:
            counts[movement_type] += 1
    return counts


def _summarize_day(
    movement_types: list[str],
    sets_by_movement_type: Optional[dict] = None,
) -> dict:
    """Summarize one day's training volume (sets, or lifts from older apps).

    - Push/pull/legs count as trained only when their share of the day's
      push/pull/legs volume is above `MIN_PRIMARY_SHARE_TO_COUNT_AS_TRAINED`,
      so a token exercise doesn't mark that type as freshly trained.
    - Core is almost always a small add-on to another day, so it is kept out
      of the shares and counts as trained whenever it appears.
    - Anything else ("unknown", unexpected values) is ignored.
    """
    counts = _volume_counts(movement_types, sets_by_movement_type)

    primary_total = sum(counts[t] for t in PRIMARY_MOVEMENT_TYPES)
    volume_share = {
        t: round(counts[t] / primary_total, Constants.VOLUME_SHARE_DECIMALS)
        for t in PRIMARY_MOVEMENT_TYPES
        if counts[t] > 0
    }
    trained = [
        t for t in PRIMARY_MOVEMENT_TYPES
        if counts[t] > 0
        and counts[t] / primary_total > Constants.MIN_PRIMARY_SHARE_TO_COUNT_AS_TRAINED
    ]
    if counts[CORE_MOVEMENT_TYPE] > 0:
        trained.append(CORE_MOVEMENT_TYPE)

    return {
        "movementTypes": trained,
        "volumeShare": volume_share,
        "volumeCounts": {t: c for t, c in counts.items() if c > 0},
    }


def _sanitize_user_notes(user_notes: Optional[str]) -> str:
    if not user_notes:
        return ""

    sanitized = str(user_notes)[:Constants.USER_NOTES_MAX_CHARS]
    sanitized = sanitized.replace("<", "").replace(">", "")
    sanitized = sanitized.replace("{", "").replace("}", "")
    return sanitized.strip()


def _build_user_notes_section(user_notes: Optional[str]) -> str:
    sanitized = _sanitize_user_notes(user_notes)
    if not sanitized:
        return ""

    return f"""
User Context (written by the user, in any language; follow it when making recommendations):
---
{sanitized}
---
"""
