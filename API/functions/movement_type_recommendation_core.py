"""Recommend movement types for today's workout based on recent training history."""
from __future__ import annotations

import json
from datetime import date, datetime
from typing import Literal, Optional

from pydantic import BaseModel, Field

from llm_agents import lazy_agent
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT
from usage_logger import track

FUNCTION_NAME = "movement_type_recommendation"

MovementType = Literal["push", "pull", "legs", "core"]


class MovementRecommendation(BaseModel):
    """Recommended movement types for today's workout."""
    movement_types: list[MovementType] = Field(default_factory=list)


_AGENT = lazy_agent(
    model_id=CLAUDE_HAIKU_MODEL,
    output_type=MovementRecommendation,
    max_tokens=MAX_TOKENS_DEFAULT,
)


def get_movement_type_recommendation(
    training_split: list[dict],
    user_notes: Optional[str] = None,
    today: Optional[date] = None,
) -> list[str]:
    """Return a list of recommended movement types for today."""
    if today is None:
        today = date.today()

    transformed_training_split = _transform_to_day_index(training_split, today)
    training_split_for_prompt = json.dumps(
        transformed_training_split, ensure_ascii=False, indent=2
    )
    recency_summary = _compute_recency_summary(transformed_training_split)
    user_notes_section = _build_user_notes_section(user_notes)

    prompt = _build_prompt(training_split_for_prompt, recency_summary, user_notes_section)

    with track(FUNCTION_NAME, CLAUDE_HAIKU_MODEL) as t:
        result = _AGENT().run_sync(prompt)
        t.record(result.usage())

    return list(result.output.movement_types)


def _build_prompt(training_split_json: str, recency_summary: str, user_notes_section: str) -> str:
    """Build the complete prompt for the model."""
    return f"""

    You are a strength coach and workout planner.
    This is a weightlifting app focused on progressive overload.

    You will receive a Historical Training Split showing workouts in chronological order.
    Each entry includes:
    - dayIndex: Relative position (0 = oldest workout in history, higher = more recent)
    - daysAgo: How many days ago this workout occurred (0 = today, 1 = yesterday, etc.)
    - movementTypes: The movement types trained in that workout

    Example Input:
    [
            {{ dayIndex: 0, daysAgo: 5, movementTypes: ["legs"] }},         // 5 days ago
            {{ dayIndex: 1, daysAgo: 3, movementTypes: ["pull"] }},         // 3 days ago
            {{ dayIndex: 2, daysAgo: 1, movementTypes: ["push", "core"] }}  // yesterday
    ]
    Example Output:
    ["legs"]
    Reasoning:
    - legs was trained 5 days ago (sufficient recovery time)
    - push was trained only 1 day ago (too recent - needs 48-72 hours recovery)
    - pull was trained 3 days ago (could work, but legs is more overdue)

    IMPORTANT: "core" is seldom trained by itself and often paired with push or pull days.
    Analyze the training history and determine which movement type the user should focus on for today's workout.
    Possible values: "push", "pull", "legs", "core"

    KEY RULES:
    1. Prioritize movement types trained longest ago (highest daysAgo value)
    2. If a movement was trained 0 days ago (today), definitely exclude it
    3. If all movements in history were trained too recently, recommend movement types NOT in the history

    Consider:
    - daysAgo tells you absolute recency for recovery decisions
    - Movement types that haven't been trained recently should be prioritized
    - If a movement type hasn't appeared in the training history, it's safe to recommend
    - Typical rest period: 48-72 hours (2-3 days) between similar movements
    - Some users could do two "leg day" workouts in their training split: one focused on quadriceps (push) and another on glutes/hamstrings (pull)

    Return ONLY a JSON array of recommended movement types for today.
    Example output: ["push", "legs"]
    Example output: ["pull"]
    Example output: ["legs", "core"]

    Do not include any explanation or additional text. Return only the JSON array.
{user_notes_section}
Historical Training Split:
{training_split_json}

{recency_summary}
"""


def _compute_recency_summary(transformed: list[dict]) -> str:
    most_recent: dict[str, tuple[int, int]] = {}
    for entry in transformed:
        for mt in entry["movementTypes"]:
            if mt not in most_recent or entry["dayIndex"] > most_recent[mt][0]:
                most_recent[mt] = (entry["dayIndex"], entry["daysAgo"])

    if not most_recent:
        return "No training history available."

    sorted_items = sorted(most_recent.items(), key=lambda x: x[1][1])

    lines = ["Most recent training per movement type:"]
    for mt, (idx, days) in sorted_items:
        day_str = "day" if days == 1 else "days"
        lines.append(f"  - {mt}: {days} {day_str} ago (dayIndex {idx})")

    return "\n".join(lines)


def _transform_to_day_index(training_split: list[dict], today: date) -> list[dict]:
    parsed = []
    for entry in training_split:
        if "date" in entry:
            try:
                workout_date = datetime.strptime(entry["date"], "%Y-%m-%d").date()
                parsed.append({
                    "date": workout_date,
                    "movementTypes": entry.get("movementTypes", []),
                })
            except ValueError:
                continue

    parsed.sort(key=lambda x: x["date"])

    transformed = []
    for idx, entry in enumerate(parsed):
        days_ago = (today - entry["date"]).days
        transformed.append({
            "dayIndex": idx,
            "daysAgo": days_ago,
            "movementTypes": entry["movementTypes"],
        })
    return transformed


def _build_user_notes_section(user_notes: Optional[str]) -> str:
    if not user_notes:
        return ""

    sanitized = str(user_notes)[:200]
    sanitized = sanitized.replace("<", "").replace(">", "")
    sanitized = sanitized.replace("{", "").replace("}", "")
    sanitized = sanitized.strip()

    if not sanitized:
        return ""

    return f"""
User Context (consider this when making recommendations):
---
{sanitized}
---
"""
