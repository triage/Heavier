"""Agent, prompt, and tool registration for the whole-history analysis.

The model never receives raw lift rows. It gets a deterministic seed digest and
five tools over an in-memory SQLite database (`history_db.py`,
`history_analysis_tools.py`), and every number it reports has to come back from
one of them. That is what decouples cost and accuracy from how long the user has
been training, and it is why the system prompt's first rule is the one about
never inventing a figure.

Structure notes:

- The agent is built **once** per Cloud Function instance and cached
  (`lazy_agent`), so the per-request database connection travels through
  `RunContext.deps`, never a closure.
- `ToolError` becomes `ModelRetry`, so a malformed query is a correction the
  model can act on rather than a crash that wastes the whole run.
- The system prompt and tool schemas are byte-identical for every user, so they
  are the cacheable prefix; the per-user digest goes in the dynamic turn.
"""
from __future__ import annotations

import json
import sqlite3
from typing import Any

from pydantic_ai import ModelRetry, RunContext
from pydantic_ai.models.anthropic import AnthropicModelSettings
from pydantic_ai.usage import UsageLimits

import history_analysis_tools as tools
from history_analysis_tools import ToolError
from llm_agents import lazy_agent
from model_config import CLAUDE_OPUS_MODEL, MAX_TOKENS_ANALYSIS

FUNCTION_NAME = "history_analysis"

# Hard ceilings. `cost_limit` is the real guardrail — a confused agent looping on
# `query` is the failure mode that turns a ~$0.23 analysis into an open-ended
# bill, and a dollar cap bounds it directly rather than by proxy.
MAX_COST_USD = 0.75
MAX_TOOL_CALLS = 40

# Advisory budget the model can see and pace itself against, so it wraps up
# gracefully instead of being severed mid-report by the hard limit above.
TASK_BUDGET_TOKENS = 60_000
TASK_BUDGETS_BETA = "task-budgets-2026-03-13"

# Below this fraction of classified lifts, movement-type conclusions are not
# trustworthy — see `_SYSTEM_PROMPT` and the coverage rule.
MIN_CLASSIFIED_FRACTION = 0.85

# Per-tool retry budget. pydantic-ai defaults to 1, which is too tight here: the
# whole reason `ToolError` becomes `ModelRetry` is to let the model fix its own
# SQL, and one attempt turns an ordinary typo into a dead run the user paid for.
# Still bounded — `tool_calls_limit` remains the backstop against looping.
TOOL_RETRIES = 3


_SYSTEM_PROMPT = """
You are a strength coach and data analyst reviewing a lifter's complete training
history in Heavier, a progressive-overload weightlifting app.

## The rule that matters most

NEVER state a number you did not get back from a tool. Do not estimate, infer,
or recall figures. If you want to say "you train push 1.2 times per week", call
a tool and use what it returns. If a tool cannot give you a number, say the
thing qualitatively or leave it out. The entire value of this analysis is that
its evidence is checkable; one invented figure destroys that.

## The data

You query an in-memory SQLite database of this user's whole logged history.

    exercises(id, name, movement_type)   movement_type: push | pull | legs | core | unknown
    lifts(id, exercise_id, day, ts, sets, reps, weight, notes)
    lift_rows                            -- the join, plus volume and total_reps

Three semantics you must respect:

1. One `lifts` row is a SET-GROUP, not a single set. `3 x 10 @ 135` is ONE row
   with sets=3, reps=10, weight=135. So volume = sets * reps * weight, and
   total reps = sets * reps. The `lift_rows` view computes both for you.
2. `weight = 0` means BODYWEIGHT, not unloaded. Never report bodyweight work as
   zero volume. Core work is heavily bodyweight, so judge it by session
   frequency and rep counts, not tonnage.
3. `day` is a calendar date. A "session" is a distinct day. A day with five push
   set-groups is one push session, not five.

## Movement-type coverage

The digest reports `classified_fraction`. Movement type is optional in the app
and is filled in automatically for user-created exercises, so it can be missing.
If coverage is below 0.85, DO NOT make confident movement-type claims — "your
core is lagging" may just mean their core exercises are unclassified. Either
caveat the claim explicitly or leave it out, and mention that some exercises
aren't categorized yet.

## How to investigate

Start from the digest you are given, then follow the evidence. A good analysis
is a chain, not a list: notice something in the summary, pull the detail that
explains it, check whether a third thing accounts for it. For example — pressing
volume looks flat, so check which push exercises stalled, find one plateaued for
months, then check push session frequency and see the training split is the
actual cause.

Prefer the dedicated tools over raw SQL for progression, frequency, and
plateaus, so your figures stay consistent. Use `query` for anything they don't
cover.

## The report

Write for the lifter, not about the data. Lead with what matters most. Be direct
about weaknesses but not discouraging, and name at least one thing going well.
Every claim gets its supporting number attached.

Format: Markdown, restricted to headings (##), **bold**, and bullet lists.
NO tables, NO HTML, NO code blocks — they do not render in this app.
Keep it under roughly 500 words. End with a concrete suggested change.
""".strip()


# --------------------------------------------------------------------------
# Tool wrappers
#
# Thin adapters over the pure, already-tested functions. Each converts
# `ToolError` into `ModelRetry` so the model can correct itself; the docstrings
# are what the model actually reads when choosing a tool, so they describe
# behaviour rather than implementation.
# --------------------------------------------------------------------------

def run_query(ctx: RunContext[sqlite3.Connection], sql: str) -> dict[str, Any]:
    """Run a read-only SQL query over the user's training history.

    Tables: `exercises(id, name, movement_type)`,
    `lifts(id, exercise_id, day, ts, sets, reps, weight, notes)`, and the view
    `lift_rows` which joins them and adds `volume` and `total_reps`.

    Remember one row is a set-group: volume is sets*reps*weight. `weight = 0`
    means bodyweight. SELECT and WITH only; results are capped at 200 rows.
    """
    try:
        return tools.query(ctx.deps, sql)
    except ToolError as exc:
        raise ModelRetry(str(exc)) from exc


def exercise_progression(
    ctx: RunContext[sqlite3.Connection],
    exercise: str,
    granularity: str = "month",
) -> dict[str, Any]:
    """Best set, estimated 1RM, and volume per period for one exercise.

    Use this rather than hand-written SQL whenever you discuss whether a lift is
    progressing, so estimated 1RM means the same thing everywhere in the report.
    `granularity` is 'week', 'month', or 'quarter'. Returns `found: false` for an
    unknown exercise name; matching is case-insensitive.
    """
    try:
        return tools.exercise_progression(ctx.deps, exercise, granularity)  # type: ignore[arg-type]
    except ToolError as exc:
        raise ModelRetry(str(exc)) from exc


def movement_type_frequency(
    ctx: RunContext[sqlite3.Connection],
    start: str | None = None,
    end: str | None = None,
) -> dict[str, Any]:
    """Sessions per week for each movement type over a date range.

    This is the tool behind claims like "you're only logging push once a week".
    A movement type counts once per day, so five push set-groups in a day is one
    push session. Dates are 'YYYY-MM-DD'; omit both for the lifetime figure.
    `unknown` is reported separately and excluded from the per-type numbers.
    """
    try:
        return tools.movement_type_frequency(ctx.deps, start, end)
    except ToolError as exc:
        raise ModelRetry(str(exc)) from exc


def detect_plateaus(
    ctx: RunContext[sqlite3.Connection],
    min_weeks: int = 8,
    min_sessions: int = 4,
) -> list[dict[str, Any]]:
    """Exercises whose best estimated 1RM has not improved in a long time.

    Returns, per exercise, the day of its all-time best and how many weeks and
    sessions have passed since without beating it. Bodyweight-only exercises are
    excluded — progress there is reps, not load, so an unchanging load is not a
    plateau.
    """
    try:
        return tools.detect_plateaus(ctx.deps, min_weeks, min_sessions)
    except ToolError as exc:
        raise ModelRetry(str(exc)) from exc


TOOLS = [run_query, exercise_progression, movement_type_frequency, detect_plateaus]


def model_settings(model_id: str = CLAUDE_OPUS_MODEL) -> AnthropicModelSettings:
    """Provider settings for the analysis run.

    Adaptive thinking (no `budget_tokens` — removed on this model family) plus a
    high effort level, since multi-hop investigation is the whole point. Caching
    the instructions and tool definitions is a global win: both are identical
    for every user, unlike the per-user digest.
    """
    return AnthropicModelSettings(
        max_tokens=MAX_TOKENS_ANALYSIS,
        anthropic_thinking={"type": "adaptive"},
        anthropic_effort="high",
        anthropic_task_budget={"type": "tokens", "total": TASK_BUDGET_TOKENS},
        anthropic_betas=[TASK_BUDGETS_BETA],
        anthropic_cache_instructions=True,
        anthropic_cache_tool_definitions=True,
    )


AGENT = lazy_agent(
    model_id=CLAUDE_OPUS_MODEL,
    output_type=str,
    max_tokens=MAX_TOKENS_ANALYSIS,
    system_prompt=_SYSTEM_PROMPT,
    deps_type=sqlite3.Connection,
    tools=TOOLS,
    model_settings=model_settings(),
    retries=TOOL_RETRIES,
)

USAGE_LIMITS = UsageLimits(cost_limit=MAX_COST_USD, tool_calls_limit=MAX_TOOL_CALLS)


def build_user_prompt(
    digest: dict[str, Any],
    preferred_language: str = "",
    user_notes: str = "",
) -> str:
    """The dynamic, per-user turn: the seed digest plus any user context.

    Pre-seeding the digest rather than making the agent call `overview()` saves a
    round trip and guarantees it starts from the same orientation every time.
    """
    sections = [
        "Here is a deterministic summary of this lifter's complete history. "
        "Every figure below came from the database; use the tools to dig into "
        "anything that looks worth explaining.",
        "```json\n" + json.dumps(digest, ensure_ascii=False, indent=2) + "\n```",
    ]

    coverage = (digest.get("movement_type_coverage") or {}).get("classified_fraction")
    if coverage is not None and coverage < MIN_CLASSIFIED_FRACTION:
        sections.append(
            f"WARNING: only {coverage:.0%} of this user's logged sets have a known "
            "movement type. Treat push/pull/legs/core conclusions as unreliable — "
            "caveat them explicitly or omit them, and note that some exercises "
            "are not categorized yet."
        )

    if user_notes:
        # Sanitized upstream, same as the other functions in this codebase.
        sections.append(f"User context (consider when advising):\n---\n{user_notes}\n---")

    if preferred_language and preferred_language.lower() != "en":
        sections.append(
            f"IMPORTANT: write the entire analysis in {preferred_language}, not English."
        )

    sections.append("Write the analysis now.")
    return "\n\n".join(sections)
