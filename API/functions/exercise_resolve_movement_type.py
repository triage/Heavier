from anthropic import Anthropic
from firebase_functions import https_fn

import json
import re

from shared_params import ANTHROPIC_API_KEY
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT

@https_fn.on_call(secrets=[ANTHROPIC_API_KEY])
def exercise_resolve_movement_type(req: https_fn.CallableRequest) -> dict[str, str | None]:
    """Take the text parameter passed to this HTTP endpoint and insert it into
    a new document in the 'messages' collection."""
    # Grab the text parameter.
    query = req.data.get("query")
    if not query:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message="No text parameter provided"
        )

    # Optional `preferredLanguage` parameter
    preferred_language = req.data.get("preferredLanguage", "")
    if preferred_language:
        preferred_language = str(preferred_language).strip()

    # Add language instruction if preferred language is specified
    language_instruction = ""
    if preferred_language and preferred_language.lower() != 'en':
        language_instruction = f"""
        NOTE: Return the JSON in English regardless of language preference.
        The movement_type values must always be: "push", "pull", "legs", "core", or "unknown" (English keywords)
        """

    prompt = f"""
        Weightlifting
        Analyze the exercise type and respond in JSON: {{ movement_type }}
        Possible values are "push" "pull" "legs" "core" or "unknown" 
        {language_instruction}
        ---
        Example: "deadlift"
        Result: {{ movement_type: "legs" }}
        ---
        Example: "bench press"
        Result: {{ movement_type: "push" }}
        ---
        Example: "lat pull-down"
        Result: {{ movement_type: "pull" }}
        ---
        Example: "ab crunch"
        Result: {{ movement_type: "core" }}
        =====
        {query}
        """
    
    client = Anthropic(api_key=ANTHROPIC_API_KEY.value)

    message = client.messages.create(
        model=CLAUDE_HAIKU_MODEL,
        max_tokens=MAX_TOKENS_DEFAULT,
        messages=[
            {
                "role": "user",
                "content": prompt,
            }
        ]
    )

    # Get the response from the message
    response = message.content[0].text

    # Strip markdown code blocks if present
    response = response.replace("```json", "").replace("```", "").strip()

    # Try to extract JSON object if there's extra text after it
    # Look for a JSON object (starts with { and ends with })
    json_match = re.search(r'\{.*\}', response, re.DOTALL)
    if json_match:
        response = json_match.group(0)

    # Convert the response to JSON
    response_json = json.loads(response)

    return response_json
