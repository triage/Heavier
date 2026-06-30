"""Generate a workout plan for today via pydantic-ai."""
from __future__ import annotations

import json
from typing import Optional

from pydantic import BaseModel, Field

from llm_agents import lazy_agent
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from usage_logger import track

FUNCTION_NAME = "workout_plan"


class RecommendedLift(BaseModel):
    weight: float = 0.0
    reps: int
    sets: int
    change: str = "maintain"
    reason: str = ""


class ExercisePlan(BaseModel):
    exerciseName: str
    movementType: str
    recommendedLift: RecommendedLift


class WorkoutPlanOutput(BaseModel):
    plan: list[ExercisePlan] = Field(default_factory=list)


_SYSTEM_PROMPT = """\
You are a weightlifting coach building a daily workout plan. The user follows
progressive overload — gradually adding weight, reps, or sets each session.

EXERCISE SELECTION
- Select 2–4 exercises per movement type for a balanced session.
- Prefer exercises that already have lift history (the user is familiar).
- For each movement type, prioritise compound movements first (bench press,
  squat, deadlift, row), then add 1–2 accessory exercises.
- Isolation and cable exercises may use higher reps (15–25+) even for
  hypertrophy goals.

PROGRESSIVE OVERLOAD RULES
- recentLifts is sorted most-recent first. Use the most recent session as the
  baseline.
- If the user completed all target sets last session → increase weight (or
  reps for endurance).
- If the user failed to complete all sets → repeat the same weight and sets.
- Identify warmup sets (significantly lighter than the heaviest sets) and
  ignore them.
- If recentLifts is empty → set change to "new_exercise" and suggest a
  sensible starting load.
- Bodyweight exercises: weight = 0.

OUTPUT FIELDS
- exerciseName, movementType: copied from the candidate exercise.
- recommendedLift.weight: float (0 for bodyweight).
- recommendedLift.reps, recommendedLift.sets: ints respecting the user's
  goal-specific rep / set range.
- recommendedLift.change: one of
  "weight_increase", "weight_decrease", "reps_increase", "maintain",
  "new_exercise".
- recommendedLift.reason: one-sentence explanation.

Example item:
{
  "exerciseName": "Bench Press",
  "movementType": "push",
  "recommendedLift": {
    "weight": 190.0,
    "reps": 5,
    "sets": 3,
    "change": "weight_increase",
    "reason": "Completed all 3 sets at 185 lb last session."
  }
}
"""


_GOAL_GUIDANCE = {
    "strength": """\
USER'S GOAL: Strength (Maximum Weight)
- Rep range: 1–6 reps per set
- Set range: 3–6 sets (do not exceed 6)
- Prioritise heavy weight with lower reps
- Progressive overload by increasing weight
""",
    "endurance": """\
USER'S GOAL: Endurance (High Reps)
- Rep range: 12+ reps per set
- Set range: 2–4 sets (do not exceed 4)
- Prioritise higher reps with lighter to moderate weight
- Volume (total reps) matters more than load
""",
    "hypertrophy": """\
USER'S GOAL: Hypertrophy (Muscle Growth)
- Rep range: 6–12 reps per set
- Set range: 3–5 sets (do not exceed 5)
- Prioritise moderate weight with moderate-to-high reps
- Increase weight when the user completes all target sets
""",
}


_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=WorkoutPlanOutput,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_LONG_RESPONSE,
)


def get_workout_plan(
    movement_types: list[str],
    exercises: list[dict],
    goal: str,
    preferred_language: Optional[str] = None,
) -> list[dict]:
    """Generate a workout plan and return it as a list of dicts (iOS wire shape)."""
    goal_section = _GOAL_GUIDANCE.get(goal, _GOAL_GUIDANCE["hypertrophy"])
    movement_types_str = ", ".join(movement_types)
    exercises_json = json.dumps(exercises, ensure_ascii=False, indent=2)

    language_note = ""
    if preferred_language and preferred_language.lower() not in ("en", "en-us", "en-gb"):
        language_note = (
            f"\nIMPORTANT: Write every 'reason' field in {preferred_language}, "
            "not English.\n"
        )

    user_prompt = f"""\
Movement types to program today: {movement_types_str}

{goal_section}{language_note}
Available exercises (each with recent lift history, most-recent first):
{exercises_json}
"""

    with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL) as t:
        result = _AGENT().run_sync(user_prompt)
        t.record(result.usage())

    plan = [item.model_dump() for item in result.output.plan]
    if not plan:
        raise ValueError("No valid plan items in model response")
    return plan
