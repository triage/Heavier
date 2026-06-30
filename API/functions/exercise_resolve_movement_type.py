from typing import Literal
from pydantic import BaseModel
from firebase_functions import https_fn

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from llm_agents import lazy_agent
from usage_logger import track

FUNCTION_NAME = "exercise_resolve_movement_type"


class MovementTypeClassification(BaseModel):
    """Maps an exercise name to a movement type bucket."""
    movement_type: Literal["push", "pull", "legs", "core", "unknown"] = "unknown"


_SYSTEM_PROMPT = """\
You classify a single weightlifting exercise into one movement type.

Allowed movement_type values: "push", "pull", "legs", "core", "unknown".
Always reply in English — these are fixed enum keys.

Examples:
- "deadlift" → { "movement_type": "legs" }
- "bench press" → { "movement_type": "push" }
- "lat pull-down" → { "movement_type": "pull" }
- "ab crunch" → { "movement_type": "core" }
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=MovementTypeClassification,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_DEFAULT,
)


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def exercise_resolve_movement_type(req: https_fn.CallableRequest) -> dict:
    """Classify a single exercise name into push/pull/legs/core/unknown."""
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No text parameter provided"
        )

    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(f"Exercise: {query}")
        t.record(result.usage())

    return result.output.model_dump()
