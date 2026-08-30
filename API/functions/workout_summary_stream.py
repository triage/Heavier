from firebase_functions import https_fn, logger

import json

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from llm_agents import stream_sse
from utils import unwrap_protobuf_wrappers
from workout_summary_core import AGENT, CACHE_TTL, FUNCTION_NAME, build_prompt_parts
from model_config import CLAUDE_SONNET_MODEL


@https_fn.on_request(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def workout_summary_stream(req: https_fn.Request) -> https_fn.Response:
    """
    Stream a workout summary using Server-Sent Events (SSE).

    This is the streaming variant of the workout_summary callable function.
    The existing callable is unchanged — this is a new, non-breaking endpoint.

    Parameters (JSON body):
        lifts: Array of lift objects from today's workout
        exerciseHistory: Optional dict mapping exercise names to their historical lifts (last 3 weeks)
        userNotes: Optional user context/notes
        preferredLanguage: Optional BCP-47 language tag

    Returns:
        text/event-stream with data: {"text": "<chunk>"} events, terminated by data: [DONE]
    """
    if req.method != "POST":
        return https_fn.Response("Method Not Allowed", status=405)

    logger.info("workout_summary_stream starting")

    data = req.get_json(silent=True) or {}

    lifts_raw = data.get("lifts")
    if lifts_raw is None:
        return https_fn.Response(
            json.dumps({"error": "Missing required 'lifts' parameter"}),
            status=400,
            content_type="application/json",
        )

    # Parse lifts param (accept JSON string or list)
    if isinstance(lifts_raw, str):
        try:
            lifts = json.loads(lifts_raw)
        except Exception:
            return https_fn.Response(
                json.dumps({"error": "Invalid JSON for 'lifts' parameter"}),
                status=400,
                content_type="application/json",
            )
    elif isinstance(lifts_raw, list):
        lifts = lifts_raw
    else:
        return https_fn.Response(
            json.dumps({"error": "Invalid 'lifts' parameter type"}),
            status=400,
            content_type="application/json",
        )

    if len(lifts) == 0:
        return https_fn.Response(
            json.dumps({"error": "No lifts provided for summary"}),
            status=400,
            content_type="application/json",
        )

    # Parse optional exerciseHistory param
    exercise_history_raw = data.get("exerciseHistory")
    exercise_history = None
    if exercise_history_raw is not None:
        if isinstance(exercise_history_raw, str):
            try:
                exercise_history = json.loads(exercise_history_raw)
            except Exception:
                return https_fn.Response(
                    json.dumps({"error": "Invalid JSON for 'exerciseHistory' parameter"}),
                    status=400,
                    content_type="application/json",
                )
        elif isinstance(exercise_history_raw, dict):
            exercise_history = exercise_history_raw
        else:
            return https_fn.Response(
                json.dumps({"error": "Invalid 'exerciseHistory' parameter type"}),
                status=400,
                content_type="application/json",
            )

    # Defensive unwrap for protobuf wrapper types and numeric strings
    processed_lifts = unwrap_protobuf_wrappers(lifts)
    processed_lifts = sorted(
        processed_lifts,
        key=lambda lift: lift.get("timestamp", ""),
    )

    # Process exercise history if provided
    processed_history = None
    if exercise_history is not None:
        processed_history = unwrap_protobuf_wrappers(exercise_history)
        for exercise_name in processed_history:
            processed_history[exercise_name] = sorted(
                processed_history[exercise_name],
                key=lambda lift: lift.get("timestamp", ""),
            )

    # Optional `userNotes` parameter for additional context
    user_notes = data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    # Optional `preferredLanguage` parameter
    preferred_language = data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    prompt_parts = build_prompt_parts(
        lifts=processed_lifts,
        exercise_history=processed_history,
        user_notes=user_notes,
        preferred_language=preferred_language,
    )

    return https_fn.Response(
        stream_sse(
            AGENT(),
            prompt_parts,
            function_name=FUNCTION_NAME,
            model_id=CLAUDE_SONNET_MODEL,
            cache_ttl=CACHE_TTL,
        ),
        status=200,
        content_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
            "Connection": "keep-alive",
        },
    )
