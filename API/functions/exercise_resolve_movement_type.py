from firebase_functions.params import StringParam
from openai import OpenAI
from firebase_functions import https_fn
from flask import Response

import json

from lift_resolve_params import OPENAI_API_KEY
from vocabulary import exercise_resolve_name

client = OpenAI(
    api_key=OPENAI_API_KEY.value,  # This is the default and can be omitted
)

@https_fn.on_call()
def exercise_resolve_movement_type(req: https_fn.CallableRequest) -> Response | dict[str, str | None]:
    """Take the text parameter passed to this HTTP endpoint and insert it into
    a new document in the 'messages' collection."""
    # Grab the text parameter.
    query = req.data.get("query")
    if not query:
        return https_fn.Response("No text parameter provided", status=400)

    prompt = f"""
        Weightlifting
        Analyze the exercise type and respond in JSON: {{ movement_type }}
        Possible values are "push" "pull" "legs" "core" or "unknown" 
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

    chat_completion = client.chat.completions.create(
        messages=[
            {
                "role": "user",
                "content": prompt,
            }
        ],
        model="gpt-4o-mini",
    )

    # Get the response from the chat completion
    response = chat_completion.choices[0].message.content
    # Replace the word ```json with ""
    response = response.replace("```json", "")
    # Replace the word ``` with ""
    response = response.replace("```", "")
    # Convert the response to JSON
    response_json = json.loads(response)

    return response_json
