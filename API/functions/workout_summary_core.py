"""Daily workout summary prompt + agent, shared by the callable and SSE-streaming endpoints.

`workout_summary` (callable) is being superseded by `workout_summary_stream`,
but mobile clients take a long time to roll off the old endpoint, so both
will keep running for a while. This module is the single place their shared
prompt-building logic lives, so a fix (or a caching change) only needs to
land once.

The static instructions are split from the per-request payload so an
Anthropic prompt-caching boundary (`CachePoint`) can sit between them — the
static block is byte-identical across every user's call to this function,
so caching it is a global win, not a per-user one. `language_instruction`
is deliberately part of the *dynamic* tail (not the static block): it has
too many possible values to bake into the cached prefix without fragmenting
it into one cache entry per language.
"""
from __future__ import annotations

import json
from typing import Any

from pydantic_ai import CachePoint

from llm_agents import lazy_agent, sonnet_model_settings
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE
from utils import response_language_name

FUNCTION_NAME = "workout_summary"
CACHE_TTL = "5m"

AGENT = lazy_agent(
    model_id=CLAUDE_SONNET_MODEL,
    output_type=str,
    max_tokens=MAX_TOKENS_LONG_RESPONSE,
    model_settings=sonnet_model_settings(MAX_TOKENS_LONG_RESPONSE),
)

_STATIC_INSTRUCTIONS = """
You are a supportive weightlifting coach providing a daily workout summary.
This is a progressive overload weightlifting app. The user's primary goal is to get stronger over time by gradually increasing weight, reps, or sets.

You will receive a JSON array of lifts from the workout session:
Example:
[
    { "timestamp": "2025-12-25T14:30:00", "exercise": "Bench Press", "weight": 185, "sets": 3, "reps": 8, "units": "lbs" },
    { "timestamp": "2025-12-25T14:45:00", "exercise": "Incline Dumbbell Press", "weight": 60, "sets": 3, "reps": 10, "units": "lbs" }
]

Your task: Provide a brief, encouraging summary of this workout.

Guidelines:
- Be supportive and positive, but honest
- Keep it concise: a short opening line, then a few sentences per exercise, then a brief closing
- Highlight what they accomplished in this workout
- Compare this workout's performance to their recent history when available — note PRs, improvements, or consistency
- If they lifted more weight or did more reps than recent sessions, celebrate the progress
- If they appear to be plateauing on an exercise, acknowledge it and offer encouragement or a small tip
- Frame feedback in terms of progressive overload - building strength over time
- Provide one small tip or encouragement for next time related to getting stronger
- Don't be overly effusive - be genuine and helpful
- If they only logged a few lifts, that's fine - celebrate showing up and putting in the work
- End with brief encouragement about their strength journey
- If user notes mention injuries, goals, or limitations, be mindful of these in your feedback
- Structure: give each exercise its own section. Start every section with a markdown level-3 heading (`### `) containing the exercise name exactly as it appears in the lift data (do not translate or rename it), followed by that exercise's text on the next lines. Use one section per distinct exercise, in the order they were performed. Put the opening line before the first heading, and put the closing encouragement under a final heading (written in the response language) after the last exercise.
    Example:
    **Great session today!** You logged 2 exercises targeting your upper body.

    ### Bench Press
    You hit **3 sets of 8 at 185 lbs** — 5 lbs more than last week.

    ### Incline Dumbbell Press
    Steady at **60 lbs for 3x10**, matching your last two sessions.

    ### Next time
    **Tip:** Try one extra rep on your last incline set.
- Do not use any other markdown headings besides the per-exercise and closing headings described above
- Highlight key parts in markdown bold using double asterisks, example:
    Example: Today you hit **3 sets of 8 at 185 lbs** on bench press — solid work.
    Example: **Great session today!** You logged 5 exercises targeting your upper body.
    Example: **Tip for next time:** Try adding 5 lbs to your working weight.
    Example: **New PR!** You increased your squat by 10 lbs compared to last week.

You also have access to the user's recent history (last 3 weeks) for each exercise performed in this workout, when provided.
Each historical lift includes a "daysAgo" field indicating how many days before this workout it was performed (e.g., daysAgo: 7 means one week before this workout).
Use this to identify progress, plateaus, or areas where they're getting stronger.
""".strip()


def build_prompt_parts(
    lifts: list[dict],
    exercise_history: dict | None,
    user_notes: str,
    preferred_language: str,
) -> list[Any]:
    """Return `[static_instructions, CachePoint, dynamic_content]` for `run_sync`/`run_stream`.

    Callers are responsible for the sanitization/sorting already applied to
    `lifts`, `exercise_history`, and `user_notes` (see the wrapper modules) —
    this function only assembles the final prompt text.
    """
    lifts_for_prompt = json.dumps(lifts, ensure_ascii=False, indent=2)

    exercise_history_section = ""
    if exercise_history is not None:
        history_for_prompt = json.dumps(exercise_history, ensure_ascii=False, indent=2)
        exercise_history_section = f"""
Exercise History (grouped by exercise name):
{history_for_prompt}
"""

    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making your summary):
---
{user_notes}
---
"""

    language_instruction = ""
    language_name = response_language_name(preferred_language)
    if language_name:
        language_instruction = f"""
IMPORTANT: Respond in {language_name}. Write the entire summary in {language_name}, not English.
"""

    dynamic_content = f"""
{language_instruction}
{exercise_history_section}
{user_notes_section}

Workout lifts:
{lifts_for_prompt}
""".strip()

    return [_STATIC_INSTRUCTIONS, CachePoint(ttl=CACHE_TTL), dynamic_content]
