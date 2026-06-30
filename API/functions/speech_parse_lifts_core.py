"""Spoken workout description → structured lift entries via pydantic-ai."""
from __future__ import annotations

from pydantic import BaseModel, Field

from llm_agents import lazy_agent
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from usage_logger import track

FUNCTION_NAME = "speech_parse_lifts"


class ParsedLift(BaseModel):
    sets: int = 1
    reps: int = 1
    weight: float | None = None


class SpeechParseLifts(BaseModel):
    lifts: list[ParsedLift] = Field(default_factory=list)
    inputUnclear: bool = False


_SYSTEM_PROMPT = """\
You parse a spoken workout description into structured lift data.

Rules:
- Each entry in "lifts" represents one distinct set-group (same reps + weight).
- Convert written-out numbers to integers ("three" → 3, "forty five" → 45).
- sets and reps must be JSON integers; weight must be a JSON number or null.
- Assume the user's preferred weight unit (passed in the user message) unless
  the user explicitly says otherwise.
- If weight is not mentioned at all, return null for weight.
- Default sets to 1 when not stated (e.g. drop-set segments each have 1 set).
- Do NOT include the exercise name — only numeric fields matter here.

Multi-weight descriptions (drop sets, pyramid sets, etc.):
When the user lists several different weights or rep counts, produce one entry
per distinct (reps, weight) combination instead of a single entry.

inputUnclear:
- Set inputUnclear=true when the input is so garbled you cannot confidently
  extract any lift data (random words unrelated to working out, pure noise).
- Set inputUnclear=false when you can extract at least one lift, even if parts
  are unclear.

Examples:
"3 sets of 10 at 145 pounds"
→ { "lifts": [{ "sets": 3, "reps": 10, "weight": 145 }], "inputUnclear": false }

"drop set, 20 reps at 100 pounds, 20 reps at 50, 20 reps at 20"
→ { "lifts": [
    { "sets": 1, "reps": 20, "weight": 100 },
    { "sets": 1, "reps": 20, "weight": 50 },
    { "sets": 1, "reps": 20, "weight": 20 }
  ], "inputUnclear": false }

"five sets of five at two twenty five"
→ { "lifts": [{ "sets": 5, "reps": 5, "weight": 225 }], "inputUnclear": false }

"pyramid set — 10 at 135, 8 at 155, 6 at 175"
→ { "lifts": [
    { "sets": 1, "reps": 10, "weight": 135 },
    { "sets": 1, "reps": 8, "weight": 155 },
    { "sets": 1, "reps": 6, "weight": 175 }
  ], "inputUnclear": false }

"20 pull-ups"
→ { "lifts": [{ "sets": 1, "reps": 20, "weight": null }], "inputUnclear": false }

"sadfjkl asjklsd fjkl 123 dkdkd"
→ { "lifts": [], "inputUnclear": true }
"""


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=SpeechParseLifts,
    system_prompt=_SYSTEM_PROMPT,
    max_tokens=MAX_TOKENS_DEFAULT,
)


def parse_speech_lifts(
    transcription: str,
    units: str = "lbs",
) -> SpeechParseLifts:
    """Parse a spoken workout description into structured lifts."""
    user_prompt = f"The user's preferred weight unit is: {units}\n\nInput:\n{transcription}"
    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(user_prompt)
        t.record(result.usage())
    return result.output
