from firebase_functions import options
from firebase_functions.params import SecretParam

ANTHROPIC_API_KEY = SecretParam("ANTHROPIC_API_KEY")
LOGFIRE_TOKEN = SecretParam("LOGFIRE_TOKEN")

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
