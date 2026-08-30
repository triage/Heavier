
from firebase_functions import https_fn
from shared_params import FUNCTION_MEMORY, FUNCTION_CONCURRENCY
import vocabulary

@https_fn.on_call(memory=FUNCTION_MEMORY, concurrency=FUNCTION_CONCURRENCY)
def exercise_resolve_name(req: https_fn.CallableRequest) -> str:
    query = req.data.get("query")
    return vocabulary.exercise_resolve_name(query)
