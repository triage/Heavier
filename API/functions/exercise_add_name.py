from firebase_functions import https_fn
from shared_params import FUNCTION_MEMORY, FUNCTION_CONCURRENCY
from vocabulary import vocabulary_add_exercise

@https_fn.on_call(memory=FUNCTION_MEMORY, concurrency=FUNCTION_CONCURRENCY)
def exercise_add_name(req: https_fn.CallableRequest) -> https_fn.Response:
    query = req.data.get("query")
    if query is None:
        return https_fn.Response("No query parameter provided", status=400)
    try:
        vocabulary_add_exercise(query)
    except Exception as e:
        return https_fn.Response(str(e), status=500)

    return https_fn.Response("Created", status=201)