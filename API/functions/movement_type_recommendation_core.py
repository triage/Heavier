"""
Core logic for movement type recommendations.
Extracted from Firebase function for testability.
"""

from anthropic import Anthropic
import json
import re
from datetime import datetime, date
from typing import Optional


# Valid movement types that can be recommended
VALID_MOVEMENT_TYPES = {"push", "pull", "legs", "core"}


def get_movement_type_recommendation(
    training_split: list[dict],
    client: Anthropic,
    model: str,
    max_tokens: int,
    user_notes: Optional[str] = None,
    today: Optional[date] = None,
) -> list[str]:
    """
    Analyze training history and recommend movement types for today's workout.

    Args:
        training_split: List of dicts with 'date' (YYYY-MM-DD) and 'movementTypes' keys
        client: Anthropic client instance
        model: Model identifier to use (e.g., claude-haiku-4-5-20251001)
        max_tokens: Maximum tokens for response
        user_notes: Optional user context for recommendations
        today: Optional date to use as "today" (defaults to date.today())

    Returns:
        List of recommended movement types (e.g., ["push", "legs"])

    Raises:
        ValueError: If response is invalid or cannot be parsed
    """
    if today is None:
        today = date.today()

    # Transform dates to dayIndex for better LLM understanding
    transformed_training_split = _transform_to_day_index(training_split)
    training_split_for_prompt = json.dumps(
        transformed_training_split, ensure_ascii=False, indent=2
    )

    # Compute summary: most recent dayIndex for each movement type
    recency_summary = _compute_recency_summary(transformed_training_split)

    # Build and sanitize user notes section
    user_notes_section = _build_user_notes_section(user_notes)

    prompt = _build_prompt(training_split_for_prompt, recency_summary, user_notes_section)

    message = client.messages.create(
        model=model,
        max_tokens=max_tokens,
        messages=[{"role": "user", "content": prompt}],
    )

    response = message.content[0].text
    return _parse_response(response)


def _compute_recency_summary(transformed: list[dict]) -> str:
    """Compute most recent dayIndex for each movement type and format as summary."""
    most_recent: dict[str, int] = {}
    for entry in transformed:
        for mt in entry["movementTypes"]:
            if mt not in most_recent or entry["dayIndex"] > most_recent[mt]:
                most_recent[mt] = entry["dayIndex"]

    if not most_recent:
        return "No training history available."

    # Sort by dayIndex ascending (lowest = trained longest ago = should be recommended)
    sorted_items = sorted(most_recent.items(), key=lambda x: x[1])

    lines = ["Most recent training per movement type (lower dayIndex = trained longer ago):"]
    for mt, idx in sorted_items:
        lines.append(f"  - {mt}: dayIndex {idx}")

    recommended = sorted_items[0][0]  # lowest dayIndex
    lines.append(f"\nRecommendation: {recommended} (trained longest ago)")

    return "\n".join(lines)


def _transform_to_day_index(training_split: list[dict]) -> list[dict]:
    """Transform date-based entries to dayIndex format, sorted ascending by date."""
    # Parse and sort by date ascending (oldest first)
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

    # Sort by date ascending (oldest first)
    parsed.sort(key=lambda x: x["date"])

    # Assign dayIndex starting from 0
    transformed = []
    for idx, entry in enumerate(parsed):
        transformed.append({
            "dayIndex": idx,
            "movementTypes": entry["movementTypes"],
        })
    return transformed


def _build_user_notes_section(user_notes: Optional[str]) -> str:
    """Build sanitized user notes section for prompt."""
    if not user_notes:
        return ""

    # Enforce 200 character limit
    sanitized = str(user_notes)[:200]
    # Remove characters that could be used for prompt injection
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


def _build_prompt(training_split_json: str, recency_summary: str, user_notes_section: str) -> str:
    """Build the complete prompt for the model."""
    return f"""

    You are a strength coach and workout planner.
    This is a weightlifting app focused on progressive overload.

    You will receive a Historical Training Split showing workouts in chronological order (dayIndex 0 = oldest, higher = more recent):
    Example Input:
    [
            {{ dayIndex: 0, movementTypes: ["legs"] }},         // oldest workout
            {{ dayIndex: 1, movementTypes: ["pull"] }},         // middle workout
            {{ dayIndex: 2, movementTypes: ["push", "core"] }}  // most recent workout
    ]
    Example Output:
    ["legs"]
    Reasoning:
    - legs was trained longest ago (lowest dayIndex where it appears), so it's prioritized

    IMPORTANT: "core" is seldom trained by itself and often paired with push or pull days.
    Analyze the training history and determine which movement type the user should focus on for today's workout.
    Possible values: "push", "pull", "legs", "core"

    KEY RULE: Recommend the movement type that was trained longest ago.
    For each movement type, find its HIGHEST dayIndex (most recent occurrence).
    The movement type with the LOWEST "most recent dayIndex" should be recommended.

    Consider:
    - Higher dayIndex = more recent workout
    - Movement types that haven't been trained recently should be prioritized
    - Rest days and recovery patterns (typically 48-72 hours between similar movements)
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


def _parse_response(response: str) -> list[str]:
    """Parse and validate the model response."""
    # Strip markdown code blocks if present
    cleaned = response.replace("```json", "").replace("```", "").strip()

    if not cleaned:
        raise ValueError("Empty response from model")

    # Try to extract JSON array if there's extra text after it
    # Look for a JSON array (starts with [ and ends with ])
    json_match = re.search(r'\[.*?\]', cleaned, re.DOTALL)
    if json_match:
        cleaned = json_match.group(0)

    try:
        movement_types = json.loads(cleaned)
    except json.JSONDecodeError as e:
        raise ValueError(f"Invalid JSON response: {e}")

    if not isinstance(movement_types, list):
        raise ValueError(f"Expected JSON array, got: {type(movement_types)}")

    # Validate all items are valid movement types
    for item in movement_types:
        if item not in VALID_MOVEMENT_TYPES:
            raise ValueError(f"Invalid movement type: {item}")

    return movement_types
