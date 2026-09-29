"""Judge whether a just-recorded lift meets today's recommended goal.

Used by `exercise_goal` when the client passes the optional `recommendedGoal`
parameter. The client (the Siri "Record a lift" intent) sends the goal it was
given earlier today, today's earlier lifts for the exercise, and the lift being
judged. The status — met, exceeded, or not met — is computed here in code from
the goal's sets, reps and weight, not total daily volume. The model only writes
the one-sentence reason Siri reads aloud, in the user's language.

The status is deliberately not left to the model: Haiku miscounted qualifying
sets in integration tests (calling 2 of 3 sets "met", and counting warm-ups
toward the goal), and the rules are plain arithmetic.

Kept separate from `exercise_goal.py` so the rules and prompt building can be
unit tested without a Firebase request or an LLM call.
"""
from __future__ import annotations

import json
from typing import Any, Literal

from pydantic import BaseModel

from llm_agents import lazy_agent
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT

# Wire values for `goalStatus`. The iOS client decodes these exact strings.
GoalStatus = Literal["exceeded", "met", "not_met"]


class GoalReasonOutput(BaseModel):
    """The sentence Siri reads aloud about the goal."""
    goalStatusReason: str


class InvalidGoalEvaluationInput(ValueError):
    """Raised when the evaluation parameters are present but malformed."""


# Haiku: it only phrases a verdict already decided in code, and it runs
# while the user is waiting on Siri, so latency matters more than depth.
EVALUATION_MODEL = CLAUDE_HAIKU_MODEL

# Weights within this fraction of the goal weight count as equal to it, so
# rounding from lb/kg conversion doesn't turn a match into a miss (or a
# "heavier than planned").
WEIGHT_TOLERANCE = 0.01

_AGENT = lazy_agent(
    model_id=EVALUATION_MODEL,
    output_type=GoalReasonOutput,
    max_tokens=MAX_TOKENS_DEFAULT,
)

_LIFT_FIELDS = ("weight", "reps", "sets")


def _number(value: Any, field: str, *, integer: bool) -> float | int:
    # bool is an int subclass; a True "weight" is a client bug, not a number.
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise InvalidGoalEvaluationInput(f"'{field}' must be a number")
    if value < 0:
        raise InvalidGoalEvaluationInput(f"'{field}' must not be negative")
    return int(value) if integer else float(value)


def _parse_lift(raw: Any, name: str) -> dict:
    """Normalize one {weight, reps, sets} object; `units` is passed through."""
    if not isinstance(raw, dict):
        raise InvalidGoalEvaluationInput(f"'{name}' must be an object")
    missing = [f for f in _LIFT_FIELDS if raw.get(f) is None]
    if missing:
        raise InvalidGoalEvaluationInput(f"'{name}' is missing {', '.join(missing)}")
    lift = {
        "weight": _number(raw["weight"], f"{name}.weight", integer=False),
        "reps": _number(raw["reps"], f"{name}.reps", integer=True),
        "sets": _number(raw["sets"], f"{name}.sets", integer=True),
    }
    units = raw.get("units")
    if isinstance(units, str) and units.strip():
        lift["units"] = units.strip()
    return lift


def parse_recommended_goal(raw: Any) -> dict:
    """Validate the `recommendedGoal` parameter (already protobuf-unwrapped)."""
    return _parse_lift(raw, "recommendedGoal")


def parse_pending_lift(raw: Any) -> dict | None:
    """Validate the optional `pendingLift` parameter."""
    if raw is None:
        return None
    return _parse_lift(raw, "pendingLift")


def parse_today_lifts(raw: Any) -> list[dict]:
    """Validate the optional `todayLifts` parameter (a list or JSON string)."""
    if raw is None:
        return []
    if isinstance(raw, str):
        try:
            raw = json.loads(raw)
        except Exception:
            raise InvalidGoalEvaluationInput("Invalid JSON for 'todayLifts'")
    if not isinstance(raw, list):
        raise InvalidGoalEvaluationInput("'todayLifts' must be a list")
    return [_parse_lift(lift, f"todayLifts[{i}]") for i, lift in enumerate(raw)]


def compute_goal_status(
    recommended_goal: dict,
    today_lifts: list[dict],
    pending_lift: dict | None,
) -> GoalStatus:
    """Decide whether today's lifts plus the pending lift meet the goal.

    A goal of "S sets of R reps at W" needs S sets that each have at least R
    reps at a weight of at least W. Sets below the goal weight (warm-ups,
    back-off sets) or short of the goal reps don't count. A goal weight of 0 is
    a bodyweight exercise: only sets and reps are judged.

    "exceeded" means the goal is met and the user went beyond it on the
    counting sets: more sets, more reps, or a heavier weight than the goal.
    """
    lifts = today_lifts + ([pending_lift] if pending_lift is not None else [])
    goal_weight = recommended_goal["weight"]
    goal_reps = recommended_goal["reps"]
    goal_sets = recommended_goal["sets"]
    bodyweight = goal_weight == 0

    def at_goal_weight(lift: dict) -> bool:
        return bodyweight or lift["weight"] >= goal_weight * (1 - WEIGHT_TOLERANCE)

    counting = [lift for lift in lifts if lift["reps"] >= goal_reps and at_goal_weight(lift)]
    counting_sets = sum(lift["sets"] for lift in counting)
    if counting_sets < goal_sets:
        return "not_met"

    more_reps = any(lift["reps"] > goal_reps for lift in counting)
    heavier = not bodyweight and any(
        lift["weight"] > goal_weight * (1 + WEIGHT_TOLERANCE) for lift in counting
    )
    if counting_sets > goal_sets or more_reps or heavier:
        return "exceeded"
    return "met"


_STATUS_DESCRIPTIONS = {
    "exceeded": "The user has met and gone beyond today's goal.",
    "met": "The user has met today's goal.",
    "not_met": "The user has not met today's goal yet.",
}


def build_reason_prompt(
    recommended_goal: dict,
    today_lifts: list[dict],
    pending_lift: dict | None,
    status: GoalStatus,
    language_name: str | None = None,
) -> str:
    """Prompt asking the model to phrase an already-decided goal status."""
    language_instruction = ""
    if language_name:
        language_instruction = (
            f"\nIMPORTANT: The 'goalStatusReason' field must be in {language_name}, not English.\n"
        )

    pending_for_prompt = (
        json.dumps(pending_lift, ensure_ascii=False)
        if pending_lift is not None
        else "none"
    )

    return f"""
You are a JSON generator for a progressive overload weightlifting app.
The user was given a goal for today for one exercise and just recorded a lift.
Whether they met the goal has already been decided — do not re-judge it:
{_STATUS_DESCRIPTIONS[status]}

A goal of "S sets of R reps at W" means S sets, each of at least R reps at a
weight of at least W. Only sets at or above the goal weight and reps count;
lighter sets are warm-ups or back-off sets. A goal weight of 0 is a bodyweight
exercise.

Write goalStatusReason: one short, encouraging sentence the user will hear
from Siri that states the verdict above and the key numbers behind it (e.g.
"That's your third set of 8 at 185, so today's goal is done." or "That's 2 of
your 3 sets of 8 at 185 — one more to go."). Plain text, no markdown.
{language_instruction}
Respond with ONLY valid JSON: {{ "goalStatusReason": string }}
No markdown. No comments. No trailing commas.
---
Today's goal:
{json.dumps(recommended_goal, ensure_ascii=False)}

Earlier lifts today:
{json.dumps(today_lifts, ensure_ascii=False)}

Lift just recorded:
{pending_for_prompt}
""".strip()


def generate_reason(
    recommended_goal: dict,
    today_lifts: list[dict],
    pending_lift: dict | None,
    status: GoalStatus,
    language_name: str | None = None,
):
    """Run the reason agent. Returns the pydantic-ai run result."""
    prompt = build_reason_prompt(recommended_goal, today_lifts, pending_lift, status, language_name)
    return _AGENT().run_sync(prompt)
