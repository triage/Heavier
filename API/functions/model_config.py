"""
Centralized configuration for Anthropic Claude models used across all functions.
Update model versions here to propagate changes across all cloud functions.
"""

# Premium model for complex reasoning tasks (workout analysis, goal calculations)
CLAUDE_SONNET_MODEL = "claude-sonnet-4-5-20250929"

# Economy model for simple classification and extraction tasks
CLAUDE_HAIKU_MODEL = "claude-haiku-4-5-20251001"

# Frontier models for the agentic whole-history analysis. These reason across
# many tool calls, so they are chosen for reasoning quality rather than context
# size — both are 1M, and the agentic design means raw history never enters the
# window anyway. NOTE: undated IDs. Unlike the Sonnet 4.5 constant above, these
# model families reject date-suffixed identifiers.
CLAUDE_OPUS_MODEL = "claude-opus-5"
CLAUDE_FABLE_MODEL = "claude-fable-5"

# TypeSafe System One model for typed classification decisions (Choice/Noul),
# used instead of Haiku when the `jev` Remote Config flag is on.
# `jev-latest` tracks TypeSafe's current Jev release; pin a dated/numbered id
# here once one has been evaluated against the integration tests.
JEV_MODEL = "jev-latest"

# Max tokens configuration
MAX_TOKENS_DEFAULT = 1024
MAX_TOKENS_LONG_RESPONSE = 2048
# Whole-history analysis: a multi-section report plus room for the tool loop.
MAX_TOKENS_ANALYSIS = 8192

