from firebase_functions import https_fn, logger

import json
from pydantic import BaseModel

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_DEFAULT
from llm_agents import lazy_agent
from usage_logger import track
from utils import unwrap_protobuf_wrappers

FUNCTION_NAME = "exercise_goal"


class ExerciseGoalOutput(BaseModel):
    """Daily goal recommendation. Field names match the iOS wire contract."""
    weight: float | None = None
    reps: int | None = None
    sets: int | None = None
    change: str | None = None
    reason: str | None = None


_SYSTEM_PROMPT = """\
You are a strength coach recommending today's goal weight/reps/sets for a
single exercise, based on the user's recent lifts of that exercise.

This is a weightlifting app focused on progressive overload.

Approach:
- Either increase weight or reps.
- When you increase weight, you probably decrease reps.
- Respect the rep and set ranges specified by the user's goal (see user prompt).
- If a lifter decreased in reps across sets, the goal should be to do identical
  sets at the previous weight.
- Identify warmup sets and ignore them.

EXERCISE-SPECIFIC REP RANGE GUIDANCE:
Some exercises benefit from higher rep ranges that exceed the typical bounds.
Consider recommending higher reps for:
- Isolation exercises with lighter loads (lateral raises, flyes, curls)
- Constant tension movements, especially cable exercises (cable crossovers,
  tricep pushdowns)
- Exercises targeting smaller muscle groups (rear delts, forearms)
- Muscles with higher slow-twitch fiber composition (calves, postural muscles
  like lower back and abs)
For these exercise types it is acceptable to recommend reps well above the
goal's typical range (e.g., 15–25+ reps for hypertrophy on calf raises or
lateral raises).

Output fields:
- weight, reps, sets: numbers (or null if unknown).
- change: a short label like "increase", "decrease", "maintain".
- reason: a brief (1-sentence) explanation of why you're recommending this goal
  (e.g., increasing weight, decreasing weight, repeating a failed goal).

Example input (recent lifts bucketed by date):
[
  { "date": "2025-12-10", "total_sets": 3, "lifts": [
      { "weight": 140, "sets": 1, "reps": 15, "units": "lbs" },
      { "weight": 200, "sets": 2, "reps": 8, "units": "lbs" },
      { "weight": 205, "sets": 1, "reps": 8, "units": "lbs" }] },
  { "date": "2025-12-08", "total_sets": 3, "lifts": [
      { "weight": 145, "sets": 1, "reps": 15, "units": "lbs" },
      { "weight": 195, "sets": 1, "reps": 9, "units": "lbs" },
      { "weight": 195, "sets": 1, "reps": 8, "units": "lbs" },
      { "weight": 195, "sets": 1, "reps": 7, "units": "lbs" }] }
]
Example output: { "weight": 200, "sets": 3, "reps": 7, "change": "maintain",
"reason": "Failed last attempt at 3 sets of 10 — repeat." }
"""


_GOAL_GUIDANCE = {
    "hypertrophy": """\
USER'S GOAL: Hypertrophy (Muscle Growth)
- Rep range: 6–12 reps per set
- Set range: 3–5 sets per exercise (do not exceed 5 sets)
- Prioritize moderate weight with moderate to high reps
- Focus on progressive overload while maintaining this rep range
- When increasing weight, ensure reps stay in the 6–12 range
- If already at 5 sets, increase weight or decrease reps/sets instead
""",
    "strength": """\
USER'S GOAL: Strength (Maximum Weight)
- Rep range: 1–6 reps per set
- Set range: 3–6 sets per exercise (do not exceed 6 sets)
- Prioritize heavy weight with lower reps
- Focus on progressive overload by increasing weight
- Lower rep ranges are preferred for strength development
- If already at 6 sets, increase weight or decrease reps/sets instead
""",
    "endurance": """\
USER'S GOAL: Endurance (High Reps)
- Rep range: 12+ reps per set
- Set range: 2–4 sets per exercise (do not exceed 4 sets)
- Prioritize higher reps with lighter to moderate weight
- Focus on maintaining or increasing reps while keeping weight moderate
- Volume (total reps) is more important than heavy weight
- If already at 4 sets, increase weight or decrease reps/sets instead
""",
}


_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=ExerciseGoalOutput,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_DEFAULT,
)


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def exercise_goal(req: https_fn.CallableRequest) -> dict:
    """Recommend today's weight/reps/sets for an exercise based on recent lifts."""

    logger.info("exercise_goal starting")

    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )

    goal = req.data.get("goal", "hypertrophy")

    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid JSON for 'lifts' parameter"
            )
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Invalid 'lifts' parameter type"
        )

    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    processed_lifts = unwrap_protobuf_wrappers(lifts)
    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False)

    goal_guidance = _GOAL_GUIDANCE.get(goal, _GOAL_GUIDANCE["hypertrophy"])

    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = (
            f"\n\nIMPORTANT: The 'reason' field must be in {preferred_language}, "
            "not English.\n"
        )

    user_prompt = f"""\
{goal_guidance}{language_instruction}
Recent lifts (bucketed by date):
{lifts_for_prompt}
"""

    try:
        with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL) as t:
            result = _AGENT().run_sync(user_prompt)
            t.record(result.usage())
    except Exception as e:
        logger.error(f"exercise_goal LLM call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )

    return result.output.model_dump()
