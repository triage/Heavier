"""
Centralized configuration for Anthropic Claude models used across all functions.
Update model versions here to propagate changes across all cloud functions.
"""

# Premium model for complex reasoning tasks (workout analysis, goal calculations)
CLAUDE_SONNET_MODEL = "claude-sonnet-4-5-20250929"

# Economy model for simple classification and extraction tasks
CLAUDE_HAIKU_MODEL = "claude-haiku-4-5-20251001"

# Max tokens configuration
MAX_TOKENS_DEFAULT = 1024
MAX_TOKENS_LONG_RESPONSE = 2048

