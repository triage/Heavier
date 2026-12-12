"""Warm-up pings for the functions Siri waits on.

Every deployed function imports the whole `main.py` graph, so a cold start
takes 20-35 s on Cloud Run, longer than Siri waits. Siri traffic is bursty
(a handful of calls per workout, then nothing), so between workouts these
functions scale to zero and the first "record a lift" of a workout lands on a
cold instance.

Rather than pay for an idle instance around the clock, the app warms these
functions when the user is plainly about to train: it opens the Today view
(their plan for the day) or an exercise, usually a minute or more before the
first Siri record. The app sends `{"warmup": true}`; the callable returns at
once, before any validation or LLM call, and the instance it started stays up
for the Siri call that follows.

`lift_resolve_params` also fills its caches during the ping (the pooled Siri
mishearings for the app's `preferredLanguage`, the Remote Config flag that
gates them, and the vocabulary), so the Siri call doesn't wait on Remote
Config or Firestore. Nobody waits on the ping, so that costs the user nothing.
"""

# Request field that marks a warm-up ping. The app sends it alone.
WARMUP_FIELD = "warmup"


def is_warmup_request(data) -> bool:
    """Whether a callable's `req.data` is a warm-up ping (`{"warmup": true}`).

    Only a JSON `true` counts, so a real request that happened to carry some
    other value in this field is never swallowed.
    """
    return isinstance(data, dict) and data.get(WARMUP_FIELD) is True


def warmup_response() -> dict:
    """What a callable returns to a warm-up ping. The app ignores it."""
    return {"warm": True}
