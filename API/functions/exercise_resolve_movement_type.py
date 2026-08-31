from typing import Literal
from pydantic import BaseModel
from firebase_functions import https_fn

from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN, FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from llm_agents import lazy_agent
from usage_logger import track
from utils import response_language_name

FUNCTION_NAME = "exercise_resolve_movement_type"


class MovementTypeClassification(BaseModel):
    """Maps an exercise name to a movement type bucket."""
    movement_type: Literal["push", "pull", "legs", "core", "unknown"] = "unknown"


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=MovementTypeClassification,
    max_tokens=MAX_TOKENS_DEFAULT,
)


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def exercise_resolve_movement_type(req: https_fn.CallableRequest) -> dict:
    """Take the text parameter passed to this HTTP endpoint and insert it into
    a new document in the 'messages' collection."""
    # Grab the text parameter.
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No text parameter provided"
        )

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # Add language instruction if preferred language is specified
    language_instruction = ""
    if response_language_name(preferred_language):
        language_instruction = f"""
        NOTE: Return the JSON in English regardless of language preference.
        The movement_type values must always be: "push", "pull", "legs", "core", or "unknown" (English keywords)
        """

    prompt = f"""
        Weightlifting
        Analyze the exercise type and respond in JSON: {{ movement_type }}
        Possible values are "push" "pull" "legs" "core" or "unknown" 
        {language_instruction}
        ---
        Example: "deadlift"
        Result: {{ movement_type: "legs" }}
        ---
        Example: "bench press"
        Result: {{ movement_type: "push" }}
        ---
        Example: "lat pull-down"
        Result: {{ movement_type: "pull" }}
        ---
        Example: "ab crunch"
        Result: {{ movement_type: "core" }}
        =====
        {query}
        """

    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage)

    return result.output.model_dump()
