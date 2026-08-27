"""
Centralized configuration for Anthropic Claude models used across all functions.
Update model versions here to propagate changes across all cloud functions.
"""

# Premium model for complex reasoning tasks (workout analysis, goal calculations)
CLAUDE_SONNET_MODEL = "claude-sonnet-4-5-20250929"

# Economy model for simple classification and extraction tasks
CLAUDE_HAIKU_MODEL = "claude-haiku-4-5-20251001"

# Current-generation Sonnet. Cheaper ($2/$10 per MTok) *and* newer than the
# CLAUDE_SONNET_MODEL pin above, which is still on Sonnet 4.5 ($3/$15) — moving
# the functions that use that constant is separate work. Used by
# lift_resolve_params: voice input arrives in any of the ten languages the app
# ships, and splitting an utterance into fields is where the economy model was
# observed to fail (returning the whole utterance as the exercise name).
CLAUDE_SONNET_5_MODEL = "claude-sonnet-5"

# Frontier models for the agentic whole-history analysis. These reason across
# many tool calls, so they are chosen for reasoning quality rather than context
# size — both are 1M, and the agentic design means raw history never enters the
# window anyway. NOTE: undated IDs. Unlike the Sonnet 4.5 constant above, these
# model families reject date-suffixed identifiers.
CLAUDE_OPUS_MODEL = "claude-opus-5"
CLAUDE_FABLE_MODEL = "claude-fable-5"

# Max tokens configuration
MAX_TOKENS_DEFAULT = 1024
MAX_TOKENS_LONG_RESPONSE = 2048
# Whole-history analysis: a multi-section report plus room for the tool loop.
MAX_TOKENS_ANALYSIS = 8192

