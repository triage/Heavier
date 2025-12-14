from openai import OpenAI
from firebase_functions import https_fn
from flask import Response

import json

from vocabulary import exercise_resolve_name

from shared_params import OPENAI_API_KEY

@https_fn.on_call()
def lift_resolve_params(req: https_fn.CallableRequest) -> Response | dict[str, str | None]:
    """Take the text parameter passed to this HTTP endpoint and insert it into
    a new document in the 'messages' collection."""
    # Grab the text parameter.
    query = req.data.get("query")
    if not query:
        return https_fn.Response("No text parameter provided", status=400)

    prompt = f"""
        Weightlifting
        Analyze and respond in JSON: {{ weight, reps, sets, exercise }}
        Any value could be null
        Remove plurals from the exercise name
        Do not omit words from the exercise name
        Include exercise movement type "push" "pull" "legs" or "core"
        ---
        Example: "I did deadlift, 1 set of 10 at 225 pounds"
        Result: {{ weight: 225, sets: 1, reps: 10, exercise: "deadlift", movementType: "legs" }}
        ---
        Example: "2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, sets: 2, reps: 10, exercise: null }}
        ---
        Example: "Let's pull down, 2 sets of 10 at 300 pounds"
        Result: {{ weight: 300, sets: 2, reps: 10, exercise: "Let's pull down", movementType: "pull" }}
        ---
        Example: "Leg press, 2 sets of 7 at 500 pounds"
        Result: {{ weight: 500, sets: 2, reps: 7, exercise: "Leg press", movementType: "legs" }}
        ---
        Example: "5 reps of barbell bench press"
        Result: {{ weight: null, sets: null, reps: 5, exercise: "Barbell bench press", movementType: "push" }}
        ---
        Example: "10 pull-ups"
        Result: {{ weight: null, sets: 1, reps: 10, exercise: "pull-up", movementType: "pull" }}
        ---
        Example: "2 sets of 20 push-ups"
        Result: {{ weight: null, sets: 2, reps: 20, exercise: "push-up", movementType: "push" }}
        =====
        {query}
        """

    client = OpenAI(
        api_key=OPENAI_API_KEY.value,  # This is the default and can be omitted
    )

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
    # Defensive: ensure we actually received something the model returned
    cleaned = response.strip()
    if not cleaned:
        return https_fn.Response("Empty response from model", status=500)
    try:
        response_json = json.loads(cleaned)
    except json.JSONDecodeError:
        return https_fn.Response(f"Invalid JSON from model: {cleaned}", status=500)

    exercise_name: str | None = response_json["exercise"]
    weight = response_json.get("weight")
    sets = response_json.get("sets")
    reps = response_json.get("reps")

    # Resolve the exercise name
    exercise_name_original = exercise_name
    if exercise_name:
        exercise_name = exercise_resolve_name(exercise_name) or exercise_name

    # return the json response of the exercise name, weight, sets, and reps
    return {
        "name": exercise_name,
        "name_original": exercise_name_original,
        "weight": weight,
        "sets": sets,
        "reps": reps,
    }
