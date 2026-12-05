from firebase_functions import options
from firebase_functions.params import SecretParam

ANTHROPIC_API_KEY = SecretParam("ANTHROPIC_API_KEY")
LOGFIRE_TOKEN = SecretParam("LOGFIRE_TOKEN")
TYPESAFE_API_KEY = SecretParam("TYPESAFE_API_KEY")
# Keys the HMAC that counts a user once per pooled Siri mishearing without
# storing their uid (siri_pool.contributor_key).
SIRI_POOL_HMAC_KEY = SecretParam("SIRI_POOL_HMAC_KEY")

# Cloud Functions gen2 defaults to 256 MiB, and that is not enough for anything
# in this codebase. Every deployed function runs the same `main.py`, so each one
# imports the whole graph — firebase_admin, pydantic-ai, the Anthropic SDK,
# logfire — which is roughly 130 MiB resident before a request is even handled.
# With the framework and one in-flight request on top, instances were being
# killed mid-call: "Memory limit of 256 MiB exceeded with 260 MiB used".
# `push_token_register` and `history_analysis_submit` already had to be raised
# for the same reason; this is that fix applied codebase-wide.
#
# Set explicitly per function rather than via `options.set_global_options`,
# whose `cpu` parameter defaults to "gcf_gen1" — calling it would silently drop
# every function to fractional CPU (and therefore concurrency 1).
FUNCTION_MEMORY = options.MemoryOption.MB_512

# Requests served simultaneously by one instance. The default is 80 (gen2 uses
# 80 whenever cpu >= 1, and cpu defaults to 1 below 2 GB), which shares a single
# 512 MiB container between 80 in-flight requests. After the ~130 MiB of import
# baseline that leaves roughly 4.75 MiB each — and an LLM call holds an httpx
# connection, a thread, and its prompt and response for the whole generation,
# so a burst would put the container straight back into the OOM this file
# exists to fix. At 10 the same headroom is ~38 MiB per request.
#
# Not set to 1: these functions take seconds to tens of seconds, so serialising
# them would mean an instance (and a cold start paying the full import cost)
# per concurrent user.
FUNCTION_CONCURRENCY = 10

# Warm instances kept for `lift_resolve_params`, the first cloud call (and the
# one the user waits on) of every Siri "record a lift". Because of the import
# graph described above, a cold start took 20-35 s (median ~26 s) in production,
# against ~1.5-2 s for the call itself on a warm instance. The app waits on this
# call with no timeout of its own, so a cold call can outlast Siri and end the
# first record after the function has gone idle in "Something went wrong".
# One instance is enough: Siri traffic is a handful of calls per session, well
# under FUNCTION_CONCURRENCY.
# Idle min instances are billed; raise only with evidence of concurrent cold
# starts.
SIRI_ENTRY_MIN_INSTANCES = 1
