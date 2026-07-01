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


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=SpeechParseLifts,
    max_tokens=MAX_TOKENS_DEFAULT,
)


def parse_speech_lifts(
    transcription: str,
    units: str = "lbs",
) -> SpeechParseLifts:
    """Parse a spoken workout description into structured lifts."""
    prompt = _build_prompt(transcription, units)
    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage())
    return result.output


def _build_prompt(transcription: str, units: str) -> str:
    return f"""
        You are parsing a spoken workout description into structured lift data.
        The user's preferred weight unit is: {units}

        Respond ONLY with a JSON object in this shape:
        {{
          "lifts": [ {{ "sets": <int>, "reps": <int>, "weight": <number | null> }}, ... ],
          "inputUnclear": <bool>
        }}

        Rules:
        - Each entry in "lifts" represents one distinct set-group (same reps + weight).
        - Convert written-out numbers to integers ("three" → 3, "forty five" → 45).
        - sets and reps must be JSON integers, weight must be a JSON number or null.
        - Assume the weight unit is "{units}" unless the user explicitly says otherwise.
        - If weight is not mentioned at all, return null for weight.
        - Default sets to 1 when not stated (e.g. drop-set segments each have 1 set).
        - Do NOT include the exercise name — only numeric fields matter here.

        IMPORTANT — Multi-weight descriptions (drop sets, pyramid sets, etc.):
        When the user lists several different weights or rep counts, produce one entry per
        distinct (reps, weight) combination instead of a single entry.

        IMPORTANT — inputUnclear:
        Set inputUnclear to true when the input is so garbled you cannot confidently
        extract any lift data (e.g. random words unrelated to working out, pure noise).
        Set inputUnclear to false when you can extract at least one lift, even if parts
        are unclear.

        ---
        Example: "3 sets of 10 at 145 pounds"
        Result: {{"lifts": [{{"sets": 3, "reps": 10, "weight": 145}}], "inputUnclear": false}}
        ---
        Example: "drop set, 20 reps at 100 pounds, 20 reps at 50, 20 reps at 20"
        Result: {{"lifts": [
          {{"sets": 1, "reps": 20, "weight": 100}},
          {{"sets": 1, "reps": 20, "weight": 50}},
          {{"sets": 1, "reps": 20, "weight": 20}}
        ], "inputUnclear": false}}
        ---
        Example: "five sets of five at two twenty five"
        Result: {{"lifts": [{{"sets": 5, "reps": 5, "weight": 225}}], "inputUnclear": false}}
        ---
        Example: "pyramid set — 10 at 135, 8 at 155, 6 at 175"
        Result: {{"lifts": [
          {{"sets": 1, "reps": 10, "weight": 135}},
          {{"sets": 1, "reps": 8, "weight": 155}},
          {{"sets": 1, "reps": 6, "weight": 175}}
        ], "inputUnclear": false}}
        ---
        Example: "20 pull-ups"
        Result: {{"lifts": [{{"sets": 1, "reps": 20, "weight": null}}], "inputUnclear": false}}
        ---
        Example: "sadfjkl asjklsd fjkl 123 dkdkd"
        Result: {{"lifts": [], "inputUnclear": true}}
        ---
        Input:
        {transcription}
    """
