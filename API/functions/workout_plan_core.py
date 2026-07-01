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


_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=WorkoutPlanOutput,
    max_tokens=MAX_TOKENS_LONG_RESPONSE,
)


def get_workout_plan(
    movement_types: list[str],
    exercises: list[dict],
    goal: str,
    preferred_language: Optional[str] = None,
) -> list[dict]:
    """Generate a workout plan and return it as a list of dicts (iOS wire shape)."""
    prompt = _build_prompt(movement_types, exercises, goal, preferred_language)

    with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage())

    plan = [item.model_dump() for item in result.output.plan]
    if not plan:
        raise ValueError("No valid plan items in model response")
    return plan


# ---------------------------------------------------------------------------
# Prompt construction
# ---------------------------------------------------------------------------

def _goal_guidance(goal: str) -> str:
    if goal == "strength":
        return """USER'S GOAL: Strength (Maximum Weight)
- Rep range: 1-6 reps per set
- Set range: 3-6 sets (do not exceed 6)
- Prioritise heavy weight with lower reps
- Progressive overload by increasing weight"""
    if goal == "endurance":
        return """USER'S GOAL: Endurance (High Reps)
- Rep range: 12+ reps per set
- Set range: 2-4 sets (do not exceed 4)
- Prioritise higher reps with lighter to moderate weight
- Volume (total reps) matters more than load"""
    # default: hypertrophy
    return """USER'S GOAL: Hypertrophy (Muscle Growth)
- Rep range: 6-12 reps per set
- Set range: 3-5 sets (do not exceed 5)
- Prioritise moderate weight with moderate-to-high reps
- Increase weight when the user completes all target sets"""


def _build_prompt(
    movement_types: list[str],
    exercises: list[dict],
    goal: str,
    preferred_language: Optional[str],
) -> str:
    goal_section = _goal_guidance(goal)
    movement_types_str = ", ".join(movement_types)
    exercises_json = json.dumps(exercises, ensure_ascii=False, indent=2)

    language_note = ""
    if preferred_language and preferred_language.lower() not in ("en", "en-us", "en-gb"):
        language_note = (
            f"\nIMPORTANT: Write every 'reason' field in {preferred_language}, not English.\n"
        )

    return f"""You are a weightlifting coach and JSON generator.
Build a workout plan for today. Movement types to program: {movement_types_str}

{goal_section}

EXERCISE SELECTION
- Select 2-4 exercises per movement type for a balanced session.
- Prefer exercises that already have lift history (the user is familiar with them).
- For each movement type, prioritise compound movements first (e.g. bench press, squat, deadlift, row), then add 1-2 accessory exercises.
- Isolation and cable exercises may use higher reps (15-25+) even for hypertrophy goals.

PROGRESSIVE OVERLOAD RULES
- recentLifts is sorted most-recent first. Use the most recent session as the baseline.
- If the user completed all target sets last session → increase weight (or reps for endurance).
- If the user failed to complete all sets → repeat the same weight and sets.
- Identify warmup sets (significantly lighter than the heaviest sets) and ignore them.
- If recentLifts is empty → set change to "new_exercise" and suggest a sensible starting load.
- Bodyweight exercises: weight = 0.
{language_note}
OUTPUT FORMAT
Respond with ONLY a valid JSON array. No markdown, no comments, no trailing commas.

[
  {{
    "exerciseName": "Bench Press",
    "movementType": "push",
    "recommendedLift": {{
      "weight": 190.0,
      "reps": 5,
      "sets": 3,
      "change": "weight_increase",
      "reason": "Completed all 3 sets at 185 lb last session."
    }}
  }}
]

Valid values for "change": weight_increase, weight_decrease, reps_increase, maintain, new_exercise

Available exercises:
{exercises_json}
"""
