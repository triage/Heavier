"""
Core logic for parsing a spoken workout description into structured lift entries.
Extracted from Firebase function for testability.
"""

from anthropic import Anthropic
import json
import re


def parse_speech_lifts(
    transcription: str,
    client: Anthropic,
    model: str,
    max_tokens: int,
    units: str = "lbs",
) -> dict:
    """
    Parse a spoken workout description into one or more structured lift entries.

    Handles both simple sets ("3 sets of 10 at 145 pounds") and multi-weight
    descriptions like drop sets ("20 reps at 100 pounds, 20 reps at 50, 20 at 20").

    Args:
        transcription: The speech-to-text output from the user.
        client: Anthropic client instance.
        model: Model identifier to use.
        max_tokens: Maximum tokens for response.
        units: Weight unit label from the user's settings (e.g. "lbs" or "kg").

    Returns:
        Dict with keys:
          - lifts: list of {reps: int, sets: int, weight: float | None}
          - inputUnclear: bool — True when the input is too garbled to parse.

    Raises:
        ValueError: If the model returns empty or invalid JSON.
    """
    prompt = _build_prompt(transcription, units)

    message = client.messages.create(
        model=model,
        max_tokens=max_tokens,
        messages=[{"role": "user", "content": prompt}],
    )

    response = message.content[0].text
    return _parse_response(response)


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


def _parse_response(response: str) -> dict:
    """Parse and validate the model response."""
    cleaned = response.replace("```json", "").replace("```", "").strip()

    if not cleaned:
        raise ValueError("Empty response from model")

    json_match = re.search(r'\{.*\}', cleaned, re.DOTALL)
    if json_match:
        cleaned = json_match.group(0)

    try:
        result = json.loads(cleaned)
    except json.JSONDecodeError as e:
        raise ValueError(f"Invalid JSON from model: {cleaned}") from e

    raw_lifts = result.get("lifts", [])
    lifts = [_coerce_lift(entry) for entry in raw_lifts if isinstance(entry, dict)]

    return {
        "lifts": lifts,
        "inputUnclear": _coerce_to_bool(result.get("inputUnclear")),
    }


def _coerce_lift(entry: dict) -> dict:
    return {
        "sets": _coerce_to_int(entry.get("sets")) or 1,
        "reps": _coerce_to_int(entry.get("reps")) or 1,
        "weight": _coerce_to_number(entry.get("weight")),
    }


def _coerce_to_number(value) -> int | float | None:
    if value is None:
        return None
    if isinstance(value, (int, float)):
        return value
    if isinstance(value, str):
        try:
            return int(value)
        except ValueError:
            pass
        try:
            return float(value)
        except ValueError:
            pass
    return None


def _coerce_to_bool(value) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.lower() in ("true", "1", "yes")
    return False


def _coerce_to_int(value) -> int | None:
    if value is None:
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value)
    if isinstance(value, str):
        try:
            return int(value)
        except ValueError:
            pass
        try:
            return int(float(value))
        except ValueError:
            pass
    return None
