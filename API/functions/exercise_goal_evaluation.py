"""Judge whether a lift the user is about to save meets today's recommended goal.

Used by `exercise_goal` when the client passes the optional `recommendedGoal`
parameter. The client (the Siri "Record a lift" intent) sends the goal it was
given earlier today, the lifts already logged today for the exercise, and the
pending lift it is about to commit. The model decides whether committing that
lift will leave the user having met, exceeded, or not yet met the goal —
judged against the goal's sets, reps and weight, not total daily volume.

Kept separate from `exercise_goal.py` so the parsing and prompt building can be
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


class GoalEvaluationOutput(BaseModel):
    """Verdict on the recommended goal. Field names match the iOS wire contract."""
    goalStatus: GoalStatus
    goalStatusReason: str | None = None


class InvalidGoalEvaluationInput(ValueError):
    """Raised when the evaluation parameters are present but malformed."""


# Haiku: this is a narrow comparison on a handful of numbers, and it runs
# while the user is waiting on Siri, so latency matters more than depth.
EVALUATION_MODEL = CLAUDE_HAIKU_MODEL

_AGENT = lazy_agent(
    model_id=EVALUATION_MODEL,
    output_type=GoalEvaluationOutput,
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


def build_evaluation_prompt(
    recommended_goal: dict,
    today_lifts: list[dict],
    pending_lift: dict | None,
    language_name: str | None = None,
) -> str:
    """Prompt asking the model whether the goal will be met once the lift is saved."""
    language_instruction = ""
    if language_name:
        language_instruction = (
            f"\nIMPORTANT: The 'goalStatusReason' field must be in {language_name}, not English.\n"
        )

    pending_for_prompt = (
        json.dumps(pending_lift, ensure_ascii=False)
        if pending_lift is not None
        else "none (judge the lifts already logged today on their own)"
    )

    return f"""
You are a JSON generator for a progressive overload weightlifting app.
The user was given a goal for today for one exercise. They are about to save
another lift for that exercise. Decide whether, once that pending lift is saved,
today's lifts will meet or exceed the goal.

A goal of "S sets of R reps at W" means S separate sets, each of at least R reps,
each at a weight of at least W.

Rules:
- Judge against the goal's sets, reps and weight. Do NOT judge by total volume
  (weight x reps x sets): many light sets or one very heavy set can beat the
  goal's volume without meeting the goal.
- Count only the working sets from today's lifts plus the pending lift. A set
  counts toward the goal only if its weight is at least the goal weight and its
  reps are at least the goal reps. Sets lighter than the goal weight (warm-ups,
  back-off sets) or with fewer reps than the goal do not count.
- Weights are in the same units throughout. Treat weights within 1% of the goal
  weight as equal to it (rounding from unit conversion).
- A goal weight of 0 is a bodyweight exercise: ignore weight and judge sets and
  reps only.
- "met": the counting sets are at least the goal's sets, and none of the
  conditions for "exceeded" hold.
- "exceeded": the goal is met AND the user went beyond it — more counting sets
  than the goal, more reps than the goal on the counting sets, or a heavier
  weight than the goal on the counting sets.
- "not_met": fewer counting sets than the goal.
- goalStatusReason: one short sentence the user will hear from Siri, e.g.
  "That's your third set of 8 at 185, so today's goal is done."
  Plain text, no markdown.
{language_instruction}
Respond with ONLY valid JSON: {{ "goalStatus": "exceeded" | "met" | "not_met", "goalStatusReason": string }}
No markdown. No comments. No trailing commas.
---
Today's goal:
{json.dumps(recommended_goal, ensure_ascii=False)}

Lifts already logged today (before the pending lift):
{json.dumps(today_lifts, ensure_ascii=False)}

Pending lift about to be saved:
{pending_for_prompt}
""".strip()


def evaluate_goal(
    recommended_goal: dict,
    today_lifts: list[dict],
    pending_lift: dict | None,
    language_name: str | None = None,
):
    """Run the evaluation agent. Returns the pydantic-ai run result."""
    prompt = build_evaluation_prompt(recommended_goal, today_lifts, pending_lift, language_name)
    return _AGENT().run_sync(prompt)
