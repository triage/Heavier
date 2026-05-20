"""
Core logic for workout plan generation.
Extracted from Firebase function for testability.
"""

from anthropic import Anthropic
import json
import re
from typing import Optional


def get_workout_plan(
    movement_types: list[str],
    exercises: list[dict],
    goal: str,
    client: Anthropic,
    model: str,
    max_tokens: int,
    preferred_language: Optional[str] = None,
) -> list[dict]:
    """
    Generate a workout plan for today based on movement types and exercise history.

    Args:
        movement_types: Movement types to program (e.g. ["push", "legs"])
        exercises: Exercise objects with keys: name, movementType, recentLifts.
                   recentLifts is a list of { date, lifts: [{ weight, reps, sets }] }
                   sorted most-recent first.
        goal: Weightlifting goal — "hypertrophy", "strength", or "endurance"
        client: Anthropic client instance
        model: Model identifier
        max_tokens: Maximum tokens for response
        preferred_language: BCP-47 tag; if set and not "en", reason fields are
                            written in that language

    Returns:
        List of plan items. Each item:
        {
            "exerciseName": str,
            "movementType": str,
            "recommendedLift": {
                "weight": float,   # 0 for bodyweight
                "reps": int,
                "sets": int,
                "change": str,     # weight_increase | weight_decrease |
                                   # reps_increase | maintain | new_exercise
                "reason": str      # one-sentence explanation
            }
        }

    Raises:
        ValueError: If the model response cannot be parsed or contains no valid items
    """
    prompt = _build_prompt(movement_types, exercises, goal, preferred_language)

    message = client.messages.create(
        model=model,
        max_tokens=max_tokens,
        messages=[{"role": "user", "content": prompt}],
    )

    return _parse_response(message.content[0].text)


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


# ---------------------------------------------------------------------------
# Response parsing
# ---------------------------------------------------------------------------

def _parse_response(response: str) -> list[dict]:
    cleaned = response.replace("```json", "").replace("```", "").strip()

    if not cleaned:
        raise ValueError("Empty response from model")

    # Extract outermost JSON array even if there is stray text around it
    json_match = re.search(r"\[.*\]", cleaned, re.DOTALL)
    if json_match:
        cleaned = json_match.group(0)

    try:
        plan = json.loads(cleaned)
    except json.JSONDecodeError as e:
        raise ValueError(f"Invalid JSON from model: {e}")

    if not isinstance(plan, list):
        raise ValueError(f"Expected JSON array, got {type(plan)}")

    valid_items = [item for item in plan if isinstance(item, dict) and _is_valid_item(item)]

    if not valid_items:
        raise ValueError("No valid plan items in model response")

    return valid_items


def _is_valid_item(item: dict) -> bool:
    if not item.get("exerciseName"):
        return False
    if not item.get("movementType"):
        return False
    rl = item.get("recommendedLift")
    if not isinstance(rl, dict):
        return False
    if rl.get("reps") is None or rl.get("sets") is None:
        return False
    return True
