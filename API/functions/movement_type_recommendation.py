from anthropic import Anthropic
from firebase_functions import https_fn, logger

import json
import re
from datetime import datetime, date
from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT


@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def movement_type_recommendation(req: https_fn.CallableRequest) -> list:

    logger.info("movement_type_recommendation starting")

    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    training_split_raw = req.data.get("trainingSplit")
    if training_split_raw is None:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Missing required 'trainingSplit' parameter"
        )

    # Parse trainingSplit param (accept JSON string or list)
    if isinstance(training_split_raw, str):
        try:
            training_split = json.loads(training_split_raw)
        except Exception:
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
                message="Invalid JSON for 'trainingSplit' parameter"
            )
    elif isinstance(training_split_raw, list):
        training_split = training_split_raw
    else:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="Invalid 'trainingSplit' parameter type"
        )

    # Defensive unwrap for protobuf wrapper types and numeric strings
    _INT_RE = re.compile(r"^-?\d+$")
    _FLOAT_RE = re.compile(r"^-?\d+\.\d+$")

    def _unwrap_protobuf_wrappers(obj):
        if isinstance(obj, dict):
            # unwrap google.protobuf.*Value wrappers
            if "@type" in obj and "value" in obj:
                return _unwrap_protobuf_wrappers(obj["value"])
            return {k: _unwrap_protobuf_wrappers(v) for k, v in obj.items()}
        if isinstance(obj, list):
            return [_unwrap_protobuf_wrappers(v) for v in obj]
        if isinstance(obj, str):
            s = obj.strip()
            if _INT_RE.match(s):
                try:
                    return int(s)
                except Exception:
                    return obj
            if _FLOAT_RE.match(s):
                try:
                    return float(s)
                except Exception:
                    return obj
            return obj
        return obj

    processed_training_split = _unwrap_protobuf_wrappers(training_split)
    logger.info(f"processed_training_split: {processed_training_split}")

    # Transform dates to daysAgo for better LLM understanding
    today = date.today()
    transformed_training_split = []
    for entry in processed_training_split:
        if "date" in entry:
            try:
                workout_date = datetime.strptime(entry["date"], "%Y-%m-%d").date()
                days_ago = (today - workout_date).days
                transformed_entry = {
                    "daysAgo": days_ago,
                    "movementTypes": entry.get("movementTypes", [])
                }
                transformed_training_split.append(transformed_entry)
            except ValueError:
                logger.warning(f"Invalid date format: {entry['date']}")
                continue

    logger.info(f"transformed_training_split: {transformed_training_split}")
    training_split_for_prompt = json.dumps(transformed_training_split, ensure_ascii=False, indent=2)

    # Optional `userNotes` parameter for additional context
    user_notes = req.data.get("userNotes", "")
    # Sanitize and limit user notes to prevent prompt injection
    if user_notes:
        # Enforce 200 character limit
        user_notes = str(user_notes)[:200]
        # Remove any XML-like tags or special characters that could be used for prompt injection
        user_notes = user_notes.replace("<", "").replace(">", "").replace("{", "").replace("}", "")
        user_notes = user_notes.strip()

    # Add user notes section if provided
    user_notes_section = ""
    if user_notes:
        user_notes_section = f"""
User Context (consider this when making recommendations):
---
{user_notes}
---
"""

    prompt = f"""

    You are a strength coach and workout planner.
    This is a weightlifting app focused on progressive overload.

    You will receive a Historical Training Split showing how many days ago each workout occurred and their associated movementTypes:
    Example Input:
    [
            {{ daysAgo: 0, movementTypes: ["push", "core"] }},  // trained today
            {{ daysAgo: 1, movementTypes: ["pull"] }},          // trained yesterday
            {{ daysAgo: 2, movementTypes: ["legs"] }}           // trained 2 days ago
    ]
    Example Output:
    ["legs"]

    Analyze the training split and determine the optimal movement type(s) for today (daysAgo: 0 represents today).
    Possible values: "push", "pull", "legs", "core"
    You may recommend multiple movement types for today
    Respect the lifter's existing training split and recovery patterns

    Consider:
    - How recently each movement type was trained (lower daysAgo = more recent)
    - Rest days and recovery patterns (typically 48-72 hours between similar movements)
    - Balance across movement types (push, pull, legs, core)
    - Training split patterns (e.g., push/pull/legs rotation)
    - Movement types that haven't been trained recently should be prioritized
    - Adequate recovery time between similar movement types
    - Some users could do two "leg day" workouts in their training split: one focused on quadriceps (push) and another on glutes/hamstrings (pull)

    Return ONLY a JSON array of recommended movement types for today.
    Example output: ["push", "legs"]
    Example output: ["pull"]
    Example output: ["legs", "core"]

    Do not include any explanation or additional text. Return only the JSON array.
{user_notes_section}
Historical Training Split:
{training_split_for_prompt}
"""

    logger.info("sending prompt to model")
    logger.info(prompt)
    try:
        message = client.messages.create(
            model=CLAUDE_HAIKU_MODEL,
            max_tokens=MAX_TOKENS_DEFAULT,
            messages=[{"role": "user", "content": prompt}]
        )
    except Exception as e:
        logger.error(f"Anthropic call failed: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Anthropic request failed"
        )

    try:
        response = message.content[0].text
    except Exception as e:
        logger.error(f"Malformed model response: {e}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Malformed model response"
        )

    # Strip markdown code blocks if present
    response = response.replace("```json", "")
    response = response.replace("```", "")

    cleaned = (response or "").strip()
    if not cleaned:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Empty response from model"
        )

    # Parse the JSON response
    try:
        movement_types = json.loads(cleaned)
        if not isinstance(movement_types, list):
            logger.error(f"Expected JSON array, got: {type(movement_types)}")
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.INTERNAL,
                message="Invalid response format from model"
            )
        return movement_types
    except json.JSONDecodeError as e:
        logger.error(f"Failed to parse JSON response: {e}, response: {cleaned}")
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message="Invalid JSON response from model"
        )

