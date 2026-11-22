from firebase_functions import https_fn
from pydantic import ValidationError

from shared_params import FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from lift_goal_progress_core import evaluate_goal_progress_payload


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
)
def lift_goal_progress(req: https_fn.CallableRequest) -> dict:
    """Judge today's sets for an exercise against its goal.

    The app calls this when today's goal came from its local cache. When the
    goal is freshly fetched, `exercise_goal` returns the same progress in its
    response (as `progress`), so there is only ever one round trip.

    Request:
        goal: { weight, reps, sets } — today's goal (weight 0 = bodyweight)
        lifts: [{ weight, reps, sets }] — today's lifts, oldest first,
               including the one just recorded, in the same unit as `goal`

    Response (see GoalProgressResult):
        { status, setsRemaining, countingSets, goal, adjusted, adjustmentReason }
    """
    data = req.data or {}
    try:
        result = evaluate_goal_progress_payload(data.get("goal"), data.get("lifts") or [])
    except (ValidationError, TypeError) as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message=str(e),
        )
    return result.model_dump()
