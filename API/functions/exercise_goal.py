from firebase_functions import https_fn, logger

import json
from pydantic import BaseModel
from pydantic_ai import CachePoint

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_DEFAULT
from llm_agents import lazy_agent
from usage_logger import track
from utils import unwrap_protobuf_wrappers, response_language_name
from error_logging import log_exception
from exercise_goal_evaluation import (
    EVALUATION_MODEL,
    InvalidGoalEvaluationInput,
    compute_goal_status,
    generate_reason,
    parse_pending_lift,
    parse_recommended_goal,
    parse_today_lifts,
)

FUNCTION_NAME = "exercise_goal"
CACHE_TTL = "5m"


class ExerciseGoalOutput(BaseModel):
    """Daily goal recommendation. Field names match the iOS wire contract."""
    weight: float | None = None
    reps: int | None = None
    sets: int | None = None
    change: str | None = None
    reason: str | None = None


_AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=ExerciseGoalOutput,
    max_tokens=MAX_TOKENS_DEFAULT,
)


def _goal_guidance(goal: str) -> str:
    if goal == "hypertrophy":
        return """
        USER'S GOAL: Hypertrophy (Muscle Growth)
        - Rep range: 6-12 reps per set
        - Set range: 3-5 sets per exercise (do not exceed 5 sets)
        - Prioritize moderate weight with moderate to high reps
        - Focus on progressive overload while maintaining this rep range
        - When increasing weight, ensure reps stay in the 6-12 range
        - If already at 5 sets, increase weight or decrease reps/sets instead
        """
    if goal == "strength":
        return """
        USER'S GOAL: Strength (Maximum Weight)
        - Rep range: 1-6 reps per set
        - Set range: 3-6 sets per exercise (do not exceed 6 sets)
        - Prioritize heavy weight with lower reps
        - Focus on progressive overload by increasing weight
        - Lower rep ranges are preferred for strength development
        - If already at 6 sets, increase weight or decrease reps/sets instead
        """
    if goal == "endurance":
        return """
        USER'S GOAL: Endurance (High Reps)
        - Rep range: 12+ reps per set
        - Set range: 2-4 sets per exercise (do not exceed 4 sets)
        - Prioritize higher reps with lighter to moderate weight
        - Focus on maintaining or increasing reps while keeping weight moderate
        - Volume (total reps) is more important than heavy weight
        - If already at 4 sets, increase weight or decrease reps/sets instead
        """
    return ""


def _build_static_instructions(goal: str) -> str:
    """The goal-guidance + rules + output-format + example block.

    Byte-identical across every user who picks the same `goal`, so it's a
    cache-control breakpoint candidate: up to 4 distinct cached prefixes
    (hypertrophy / strength / endurance / unrecognized-goal), each shared
    globally across every user on that goal. Does NOT include
    `language_instruction` or the lifts payload — those vary too much
    (or are per-request data) to bake into the cached prefix, and must stay
    contiguous with the rest of the dynamic tail, not interleaved here.
    """
    goal_guidance = _goal_guidance(goal)
    return f"""
        You are a JSON generator
        Weightlifting
        Progressive overload
        Recommend my daily goal based on previous lifts
        {goal_guidance}
        EXERCISE-SPECIFIC REP RANGE GUIDANCE:
        Some exercises benefit from higher rep ranges that exceed the typical bounds above. Consider recommending higher reps for:
        - Isolation exercises with lighter loads (e.g., lateral raises, flyes, curls)
        - Constant tension movements, especially cable exercises (e.g., cable crossovers, tricep pushdowns)
        - Exercises targeting smaller muscle groups (e.g., rear delts, forearms)
        - Muscles with higher slow-twitch fiber composition that respond better to higher reps (e.g., calves, postural muscles like lower back and abs)
        For these exercise types, it is acceptable to recommend reps well above the goal's typical range (e.g., 15-25+ reps for hypertrophy on calf raises or lateral raises).

        Suggestion: Either increase weight or reps
        Suggestion: When you increase weight, you probably decrease reps
        Suggestion: Respect rep ranges based on the user's goal, but adjust for exercise type as noted above
        Suggestion: If a lifter decreases in reps over sets, goal should be to do identical sets
        Suggestion: Respect the set ranges specified in the user's goal above
        Suggestion: Identify warmup sets and ignore them
        Input: recent lifts, bucketed by date
        Analyze and respond with today's goal in JSON: {{ weight, reps, sets, change, reason }}
        The 'reason' field should be a brief (1-sentence) explanation of why you're recommending this goal (e.g., increasing weight, decreasing weight, or trying a failed goal again).
        Respond with ONLY valid JSON.
        No markdown.
        No comments.
        No trailing commas.
        ---
        Example:
        =====
          [
              {{
                "date": "2025-12-10",
                "total_sets": 3,
                "lifts": [
                    {{ weight: 140, sets: 1, reps: 15, units: "lbs" }},
                    {{ weight: 200, sets: 2, reps: 8, units: "lbs" }},
                    {{ weight: 205, sets: 1, reps: 8, units: "lbs" }}]
                ]
              }},
              {{
                "date": "2025-12-08",
                "total_sets": 3,
                "lifts": [
                    {{ weight: 145, sets: 1, reps: 15, units: "lbs" }},
                    {{ weight: 195, sets: 1, reps: 9, units: "lbs" }},
                    {{ weight: 195, sets: 1, reps: 8, units: "lbs" }},
                    {{ weight: 195, sets: 1, reps: 7, units: "lbs" }}]
                ]
              }},
          ]
        =====
        Example output: {{ weight: 200, sets: 3, reps: 7, change: "maintain", reason: "Failed last attempt at 3 sets of 10 -> repeat." }}
        """.strip()


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def exercise_goal(req: https_fn.CallableRequest) -> dict:
    """Recommend today's goal for an exercise, or judge progress against one.

    Recommendation mode (default):
        lifts: recent lifts, bucketed by date (required)
        goal: hypertrophy | strength | endurance (optional)
        preferredLanguage: BCP-47 tag for the 'reason' text (optional)
        Returns: weight, reps, sets, change, reason

    Evaluation mode (when the optional `recommendedGoal` is sent):
        recommendedGoal: {weight, reps, sets, units?} — the goal given earlier today
        todayLifts: [{weight, reps, sets}] earlier today, excluding pendingLift (optional)
        pendingLift: {weight, reps, sets} the lift being judged (optional)
        preferredLanguage: BCP-47 tag for 'goalStatusReason' (optional)
        Returns: the recommended goal echoed back (weight, reps, sets, change,
        reason) plus goalStatus ("exceeded" | "met" | "not_met", computed in
        code from sets/reps/weight) and goalStatusReason (a model-written
        sentence, or null if that call failed). `lifts` is not required.

    Clients that never send `recommendedGoal` get the original behavior.
    """

    logger.info("starting")

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    recommended_goal_raw = req.data.get("recommendedGoal")
    if recommended_goal_raw is not None:
        return _evaluate_recommended_goal(req, recommended_goal_raw, preferred_language)

    # Require the `lifts` parameter (must not be None)
    lifts_raw = req.data.get("lifts")
    if lifts_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' parameter"
        )

    # Optional `goal` parameter (hypertrophy, strength, or endurance)
    goal = req.data.get("goal", "hypertrophy")

    lifts = None
    # If the client sends a JSON string, parse it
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

    # Include lifts in the prompt so the model can consider them when producing goals
    processed_lifts = unwrap_protobuf_wrappers(lifts)
    lifts_for_prompt = json.dumps(processed_lifts, ensure_ascii=False)

    # If we have a lifts history, use the progressive-overload prompt to recommend a daily goal
    if lifts is not None:
        static_instructions = _build_static_instructions(goal)

        # Add language instruction if preferred language is specified. Kept
        # in the dynamic tail (not the static block) since it has too many
        # possible values to bake into the cached prefix.
        language_instruction = ""
        language_name = response_language_name(preferred_language)
        if language_name:
            language_instruction = f"""
        IMPORTANT: The 'reason' field must be in {language_name}, not English.
        """

        dynamic_content = f"""
        {language_instruction}
        ---
        Input below:
        {lifts_for_prompt}
        """.strip()

        prompt_parts = [static_instructions, CachePoint(ttl=CACHE_TTL), dynamic_content]
    else:
        # If lifts is None, return an error (require lifts to be provided).
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'lifts' data"
        )

    try:
        with track(FUNCTION_NAME, CLAUDE_SONNET_MODEL, cache_ttl=CACHE_TTL) as t:
            result = _AGENT().run_sync(prompt_parts)
            t.record(result.usage)
    except Exception as e:
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: LLM call failed")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e)
        )

    return result.output.model_dump()


def _evaluate_recommended_goal(
    req: https_fn.CallableRequest,
    recommended_goal_raw,
    preferred_language: str,
) -> dict:
    """Evaluation mode: will saving the pending lift meet today's goal?"""
    try:
        recommended_goal = parse_recommended_goal(unwrap_protobuf_wrappers(recommended_goal_raw))
        today_lifts = parse_today_lifts(unwrap_protobuf_wrappers(req.data.get("todayLifts")))
        pending_lift = parse_pending_lift(unwrap_protobuf_wrappers(req.data.get("pendingLift")))
    except InvalidGoalEvaluationInput as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message=str(e)
        )

    # The verdict is computed in code; the model only phrases it. A failed
    # reason call still returns the verdict, since Siri can speak it without one.
    status = compute_goal_status(recommended_goal, today_lifts, pending_lift)
    reason: str | None = None
    try:
        with track(FUNCTION_NAME, EVALUATION_MODEL) as t:
            result = generate_reason(
                recommended_goal,
                today_lifts,
                pending_lift,
                status,
                response_language_name(preferred_language),
            )
            t.record(result.usage)
        reason = result.output.goalStatusReason.strip() or None
    except Exception as e:
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: goal reason LLM call failed")

    # Echo the goal so the response stays a superset of the recommendation shape.
    echoed = ExerciseGoalOutput(
        weight=recommended_goal["weight"],
        reps=recommended_goal["reps"],
        sets=recommended_goal["sets"],
        change=recommended_goal_raw.get("change") if isinstance(recommended_goal_raw, dict) else None,
        reason=recommended_goal_raw.get("reason") if isinstance(recommended_goal_raw, dict) else None,
    ).model_dump()
    return {**echoed, "goalStatus": status, "goalStatusReason": reason}
