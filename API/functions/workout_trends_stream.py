from firebase_functions import https_fn, logger

import json

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from llm_agents import stream_sse
from utils import unwrap_protobuf_wrappers
from workout_trends_core import AGENT, CACHE_TTL, FUNCTION_NAME_STREAM, build_prompt_parts
from model_config import CLAUDE_SONNET_MODEL


@https_fn.on_request(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def workout_trends_stream(req: https_fn.Request) -> https_fn.Response:
    """
    Stream a workout trends analysis using Server-Sent Events (SSE).

    This is the streaming variant of the workout_trends callable function.
    The existing callable is unchanged — this is a new, non-breaking endpoint.

    The client should first call the movement_type_recommendation callable to obtain
    the movementTypeRecommendation, then pass it here along with the lifts.

    Parameters (JSON body):
        lifts: Array of lift objects from the past ~2 weeks
        movementTypeRecommendation: Optional list of recommended movement types (from movement_type_recommendation)
        trainingSplit: Optional list of {date, movementTypes} objects
        userNotes: Optional user context/notes
        preferredLanguage: Optional BCP-47 language tag

    Returns:
        text/event-stream with data: {"text": "<chunk>"} events, terminated by data: [DONE]
    """
    if req.method != "POST":
        return https_fn.Response("Method Not Allowed", status=405)

    logger.info("workout_trends_stream starting")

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

    # Parse optional trainingSplit param
    training_split = None
    training_split_raw = data.get("trainingSplit")
    if training_split_raw is not None:
        if isinstance(training_split_raw, str):
            try:
                training_split = json.loads(training_split_raw)
            except Exception:
                return https_fn.Response(
                    json.dumps({"error": "Invalid JSON for 'trainingSplit' parameter"}),
                    status=400,
                    content_type="application/json",
                )
        elif isinstance(training_split_raw, list):
            training_split = training_split_raw
        else:
            return https_fn.Response(
                json.dumps({"error": "Invalid 'trainingSplit' parameter type"}),
                status=400,
                content_type="application/json",
            )

    # Parse optional movementTypeRecommendation param
    movement_type_recommendation = None
    movement_type_recommendation_raw = data.get("movementTypeRecommendation")
    if movement_type_recommendation_raw is not None:
        if isinstance(movement_type_recommendation_raw, str):
            try:
                movement_type_recommendation = json.loads(movement_type_recommendation_raw)
            except Exception:
                return https_fn.Response(
                    json.dumps({"error": "Invalid JSON for 'movementTypeRecommendation' parameter"}),
                    status=400,
                    content_type="application/json",
                )
        elif isinstance(movement_type_recommendation_raw, list):
            movement_type_recommendation = movement_type_recommendation_raw
        else:
            return https_fn.Response(
                json.dumps({"error": "Invalid 'movementTypeRecommendation' parameter type"}),
                status=400,
                content_type="application/json",
            )

    # Optional `preferredLanguage` parameter
    preferred_language = data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # Defensive unwrap for protobuf wrapper types and numeric strings
    processed_lifts = unwrap_protobuf_wrappers(lifts)

    processed_training_split = None
    if training_split is not None:
        processed_training_split = unwrap_protobuf_wrappers(training_split)

    # Optional `userNotes` parameter for additional context
    user_notes = data.get("userNotes", "")
    if user_notes:
        user_notes = str(user_notes)[:200]
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    processed_movement_type_recommendation = None
    if movement_type_recommendation is not None:
        processed_movement_type_recommendation = unwrap_protobuf_wrappers(movement_type_recommendation)

    prompt_parts = build_prompt_parts(
        variant="stream",
        lifts=processed_lifts,
        training_split=processed_training_split,
        movement_type_recommendation=processed_movement_type_recommendation,
        user_notes=user_notes,
        preferred_language=preferred_language,
    )

    return https_fn.Response(
        stream_sse(
            AGENT(),
            prompt_parts,
            function_name=FUNCTION_NAME_STREAM,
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
