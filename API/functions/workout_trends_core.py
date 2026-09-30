"""Workout trends analysis prompt + agent, shared by the callable and SSE-streaming endpoints.

Same rationale as `workout_summary_core.py`: the callable (`workout_trends`)
and the SSE-streaming endpoint (`workout_trends_stream`) share almost all of
their prompt-building logic, so it lives here once.

Unlike `workout_summary`, the two endpoints intentionally ask for slightly
different output shape — the streaming endpoint requests a shorter, 1-3
paragraph response with fewer suggestion bullets, tuned for perceived
latency. That distinction is preserved via two closing-instruction variants
built on a shared preamble, rather than collapsing them into one prompt.

The static instructions (preamble + variant closing) are split from the
per-request payload so a `CachePoint` boundary can sit between them — the
static block is byte-identical across every user's call to a given variant,
so caching it is a global win. `language_instruction`, the actual
`trainingSplit`/`movementTypeRecommendation` JSON, and `userNotes` all live
in the dynamic tail — they vary too much (or are simply per-request data) to
bake into the cached prefix. The "you may receive a training split" explainer
text, by contrast, is boilerplate copy and now lives unconditionally in the
static block (previously it was only included when trainingSplit was
present, which would have fragmented the cache into "with explainer" /
"without" variants for no benefit).
"""
from __future__ import annotations

import json
from typing import Any, Literal

from pydantic_ai import CachePoint

from llm_agents import lazy_agent, sonnet_model_settings
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from utils import response_language_name

FUNCTION_NAME = "workout_trends"
FUNCTION_NAME_STREAM = "workout_trends_stream"
CACHE_TTL = "5m"

AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=str,
    max_tokens=MAX_TOKENS_LONG_RESPONSE,
    model_settings=sonnet_model_settings(MAX_TOKENS_LONG_RESPONSE),
)

_COMMON_PREAMBLE = """
You are a strength coach and data analyst
This is a weightlifting app focused on progressive overload.
You will receive a JSON array of recent lifts (last ~2 weeks):
Example:
[
        { timestamp: "2025-12-25", exercise: "Include Bench Press", weight: 140, sets: 3, reps: 15, units: "lbs" },
        { timestamp: "2025-12-24", exercise: "Incline Dumbbell Press", weight: 200, sets: 2, reps: 8, units: "lbs" },
        { timestamp: "2025-12-23", exercise: "Barbell Row", weight: 205, sets: 1, reps: 8, units: "lbs" }
]

You may also receive a historical Training Split containing dates and their associated movementTypes:
Example:
[
        { date: "2025-12-25", movementTypes: ["push", "core"] },
        { date: "2025-12-24", movementTypes: ["pull"] },
        { date: "2025-12-23", movementTypes: ["legs"] }
]

Use the training split to understand their structured workout schedule and movement type patterns.
Some users may do two "leg day" in their training split: one focused on quadriceps (push) and another on glutes/hamstrings (pull).
""".strip()

_CALLABLE_CLOSING = """
Return: concise, unformatted text describing trends, progress, weaknesses, and recommendations.
Focus on the recommended muscle group or movement type for today based on their training split
Suggestion: Begin with a recommendation of today's muscle group/movement type
Suggestion: (optional) Identify when they deviated from or missed planned movementTypes
Suggestion: Analyze training volume and intensity per movement type
Suggestion: Provide actionable advice for next sessions
Suggestion: Look for evidence of progressive overload
Suggestion: Notice when they hit a plateau
Suggestion: Provide some encouragement
Suggestion: Consider a training split for "leg day" could also be "push" that works quadriceps or "pull" targeting glutes/hamstrings
Highlight key parts and headings in markdown bold, example:
    Example: Over the past two weeks **you've steadily increased volume** on pressing movements, but **horizontal pulling has lagged behind**.
    Example: **Highlights:**
""".strip()

_STREAM_CLOSING = """
Return: 1-3 short paragraphs of concise, unformatted text describing trends, progress, weaknesses, and recommendations.
Focus on the recommended muscle group or movement type for today based on their training split
Suggestion: Begin with a recommendation of today's muscle group/movement type
Suggestion: (optional) Identify over-training a muscle group
Suggestion: Analyze training volume and intensity
Suggestion: Identify when they hit a plateau, and provide advice to bust through
Suggestion: Provide some encouragement
Highlight key parts and headings in markdown bold, example:
    Example: Over the past two weeks **you've steadily increased volume** on pressing movements, but **horizontal pulling has lagged behind**.
    Example: **Highlights:**
""".strip()

_STATIC_INSTRUCTIONS = {
    "callable": _COMMON_PREAMBLE + "\n\n" + _CALLABLE_CLOSING,
    "stream": _COMMON_PREAMBLE + "\n\n" + _STREAM_CLOSING,
}


def build_prompt_parts(
    variant: Literal["callable", "stream"],
    lifts: list[dict],
    training_split: list[dict] | None,
    movement_type_recommendation: list | None,
    user_notes: str,
    preferred_language: str,
) -> list[Any]:
    """Return `[static_instructions, CachePoint, dynamic_content]` for `run_sync`/`run_stream`.

    Callers are responsible for the sanitization/unwrapping already applied
    to `lifts`, `training_split`, `movement_type_recommendation`, and
    `user_notes` (see the wrapper modules) — this function only assembles
    the final prompt text.
    """
    lifts_for_prompt = json.dumps(lifts, ensure_ascii=False, indent=2)

    training_split_section = ""
    if training_split is not None:
        training_split_for_prompt = json.dumps(training_split, ensure_ascii=False, indent=2)
        training_split_section = f"""
Historical Training Split:
{training_split_for_prompt}
"""

    movement_type_focus_section = ""
    if movement_type_recommendation is not None:
        movement_type_recommendation_for_prompt = json.dumps(
            movement_type_recommendation, ensure_ascii=False, indent=2
        )
        movement_type_focus_section = f"""
Recommended Movement Types for Today:
{movement_type_recommendation_for_prompt}

IMPORTANT: Focus your analysis and recommendations ONLY on exercises and lifts related to these movement types. Ignore or de-emphasize lifts from other movement types.
"""

    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making recommendations):
---
{user_notes}
---
"""

    language_instruction = ""
    language_name = response_language_name(preferred_language)
    if language_name:
        language_instruction = f"""
IMPORTANT: Respond in {language_name}. Write the entire analysis in {language_name}, not English.
"""

    dynamic_content = f"""
{language_instruction}
{training_split_section}
{movement_type_focus_section}
{user_notes_section}
Input lifts:
{lifts_for_prompt}
""".strip()

    return [_STATIC_INSTRUCTIONS[variant], CachePoint(ttl=CACHE_TTL), dynamic_content]
