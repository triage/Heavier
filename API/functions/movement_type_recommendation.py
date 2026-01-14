from openai import OpenAI
from firebase_functions import https_fn, logger
from flask import Response

import json
import re
from shared_params import OPENAI_API_KEY


@https_fn.on_call()
def movement_type_recommendation(req: https_fn.CallableRequest) -> Response | list:

    logger.info("movement_type_recommendation starting")

    client = OpenAI(api_key=OPENAI_API_KEY.value)

    training_split_raw = req.data.get("trainingSplit")
    if training_split_raw is None:
        return https_fn.Response("Missing required 'trainingSplit' parameter", status=400)

    # Parse trainingSplit param (accept JSON string or list)
    if isinstance(training_split_raw, str):
        try:
            training_split = json.loads(training_split_raw)
        except Exception:
            return https_fn.Response("Invalid JSON for 'trainingSplit' parameter", status=400)
    elif isinstance(training_split_raw, list):
        training_split = training_split_raw
    else:
        return https_fn.Response("Invalid 'trainingSplit' parameter type", status=400)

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

    training_split_for_prompt = json.dumps(processed_training_split, ensure_ascii=False, indent=2)

    prompt = f"""
    
    You are a strength coach and workout planner.
    This is a weightlifting app focused on progressive overload.
    
    You will receive a Historical Training Split containing dates and their associated movementTypes:
    Example Input:
    [
            {{ date: "2025-12-25", movementTypes: ["push", "core"] }},
            {{ date: "2025-12-24", movementTypes: ["pull"] }},
            {{ date: "2025-12-23", movementTypes: ["legs"] }}
    ]
    Example Output:
    ["legs"]
    
    Analyze the training split and determine the optimal movement type(s) for today.
    Possible values: "push", "pull", "legs", "core"
    You may recommend multiple movement types for today
    Respect the lifter's existing training split
        
    Consider:
    - The frequency of each movement type in the recent history
    - Rest days and recovery patterns
    - Balance across movement types (push, pull, legs, core)
    - Training split patterns (e.g., push/pull/legs rotation)
    - When each movement type was last trained
    - Adequate recovery time between similar movement types
    
    Return ONLY a JSON array of recommended movement types for today.
    Example output: ["push", "legs"]
    Example output: ["pull"]
    Example output: ["legs", "core"]
    
    Do not include any explanation or additional text. Return only the JSON array.

Historical Training Split:
{training_split_for_prompt}
"""

    logger.info("sending prompt to model")
    logger.info(prompt)
    try:
        chat_completion = client.chat.completions.create(
            messages=[{"role": "user", "content": prompt}],
            model="gpt-4o-mini",
        )
    except Exception as e:
        logger.error(f"OpenAI call failed: {e}")
        return https_fn.Response("OpenAI request failed", status=500)

    try:
        response = chat_completion.choices[0].message.content
    except Exception as e:
        logger.error(f"Malformed model response: {e}")
        return https_fn.Response("Malformed model response", status=500)

    cleaned = (response or "").strip()
    if not cleaned:
        return https_fn.Response("Empty response from model", status=500)

    # Parse the JSON response
    try:
        movement_types = json.loads(cleaned)
        if not isinstance(movement_types, list):
            logger.error(f"Expected JSON array, got: {type(movement_types)}")
            return https_fn.Response("Invalid response format from model", status=500)
        return movement_types
    except json.JSONDecodeError as e:
        logger.error(f"Failed to parse JSON response: {e}, response: {cleaned}")
        return https_fn.Response("Invalid JSON response from model", status=500)

