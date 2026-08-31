"""Wiring tests for the history-analysis agent.

`TestModel` drives the agent through every registered tool with generated
arguments and makes no API call, so tool registration, the deps plumbing that
carries the per-request database, and the ToolError -> ModelRetry path are all
verifiable for free. Only quality evaluation needs real spend.
"""
import sys
from datetime import date, timedelta
from unittest.mock import MagicMock

import pytest

# Several existing test modules replace `sys.modules['firebase_functions']` with
# a MagicMock at import time, and at least one of them does so without also
# providing `.params`. pytest collects alphabetically, so whether that has
# already happened depends on which files are in the run — this module passes in
# isolation but not in a full-suite run otherwise. Our import chain
# (history_analysis_core -> llm_agents -> shared_params) needs
# `firebase_functions.params`, so reconcile the two entries before importing.
if isinstance(sys.modules.get("firebase_functions"), MagicMock):
    sys.modules.setdefault("firebase_functions.params", MagicMock())
from pydantic_ai import ModelRetry, RunContext
from pydantic_ai.models.test import TestModel
from pydantic_ai.usage import UsageLimits

import history_analysis_core as core
from history_analysis_tools import overview
from history_db import build_db

START = date(2025, 1, 6)


def _day(week: int, offset: int = 0) -> str:
    return (START + timedelta(weeks=week, days=offset)).isoformat()


def _payload(weeks: int = 12, classified: bool = True) -> dict:
    exercises = [
        {"id": "e-bench", "name": "Incline Bench Press",
         "movementType": "push" if classified else None},
        {"id": "e-row", "name": "Barbell Row",
         "movementType": "pull" if classified else None},
    ]
    lifts, n = [], 0
    for w in range(weeks):
        for ex, off, wt in (("e-bench", 0, 135 + w), ("e-row", 2, 155 + w)):
            n += 1
            lifts.append({
                "id": f"l-{n}", "exerciseId": ex, "day": _day(w, off),
                "sets": 3, "reps": 8, "weight": float(wt), "notes": None,
            })
    return {"units": "lb", "exercises": exercises, "lifts": lifts}


@pytest.fixture
def conn():
    return build_db(_payload())


@pytest.fixture
def agent():
    """The real agent, with its model swapped for an offline stub."""
    return core.AGENT()


# --------------------------------------------------------------------------
# Agent construction and tool registration
# --------------------------------------------------------------------------

def test_agent_builds_without_an_api_key(agent):
    """lazy_agent defers construction, but building must not require a live key."""
    assert agent is not None


def test_agent_is_cached_across_calls():
    """One agent per instance — rebuilding per request would drop the model cache."""
    assert core.AGENT() is core.AGENT()


def _scripted_model(calls: list[tuple[str, dict]]):
    """A FunctionModel that issues exactly `calls`, then answers with text.

    Preferred over bare TestModel here: TestModel invents argument values, so a
    tool that validates its input (as `run_query` must) rejects them. Driving
    real arguments proves the tools actually work through the agent, which is
    the thing worth asserting.
    """
    from pydantic_ai.messages import ModelResponse, TextPart, ToolCallPart
    from pydantic_ai.models.function import AgentInfo, FunctionModel

    def respond(messages, info: AgentInfo) -> ModelResponse:
        if not any(
            getattr(part, "part_kind", "") == "tool-return"
            for message in messages for part in message.parts
        ):
            return ModelResponse(parts=[ToolCallPart(name, args) for name, args in calls])
        return ModelResponse(parts=[TextPart("## Analysis\n\n**Done.**")])

    return FunctionModel(respond)


ALL_TOOL_CALLS = [
    ("run_query", {"sql": "SELECT COUNT(*) FROM lift_rows"}),
    ("exercise_progression", {"exercise": "Incline Bench Press", "granularity": "month"}),
    ("movement_type_frequency", {}),
    ("detect_plateaus", {"min_weeks": 4, "min_sessions": 2}),
]


def test_all_four_tools_are_registered_and_reachable(agent, conn):
    """Every tool the prompt advertises must actually be callable."""
    with agent.override(model=_scripted_model(ALL_TOOL_CALLS)):
        result = agent.run_sync("analyse", deps=conn)

    called = {
        part.tool_name
        for message in result.all_messages()
        for part in message.parts
        if getattr(part, "part_kind", "") == "tool-call"
    }
    assert called == {
        "run_query",
        "exercise_progression",
        "movement_type_frequency",
        "detect_plateaus",
    }
    assert "Analysis" in result.output


def test_tools_receive_the_request_scoped_connection(agent, conn):
    """The connection must arrive via deps, not a closure captured at build time.

    Also covers the thread hop: the agent runs sync tools on worker threads, so
    a thread-bound connection would fail right here.
    """
    with agent.override(model=_scripted_model(ALL_TOOL_CALLS)):
        result = agent.run_sync("analyse", deps=conn)

    returns = {
        part.tool_name: part.content
        for message in result.all_messages()
        for part in message.parts
        if getattr(part, "part_kind", "") == "tool-return"
    }
    # Real data from the populated database, not empty or error payloads.
    assert returns["run_query"]["rows"][0][0] > 0
    assert returns["exercise_progression"]["found"] is True
    assert returns["movement_type_frequency"]["per_week"]["push"] > 0


def test_model_can_recover_from_its_own_bad_sql(agent, conn):
    """A rejected query should be a correction, not the end of a paid run."""
    from pydantic_ai.messages import ModelResponse, TextPart, ToolCallPart
    from pydantic_ai.models.function import AgentInfo, FunctionModel

    attempts = {"n": 0}

    def respond(messages, info: AgentInfo) -> ModelResponse:
        attempts["n"] += 1
        if attempts["n"] == 1:
            return ModelResponse(parts=[ToolCallPart("run_query", {"sql": "DROP TABLE lifts"})])
        if attempts["n"] == 2:
            return ModelResponse(parts=[ToolCallPart("run_query", {"sql": "SELECT COUNT(*) FROM lifts"})])
        return ModelResponse(parts=[TextPart("## Analysis\n\n**Recovered.**")])

    with agent.override(model=_scripted_model([])):
        pass  # ensure the agent is built before overriding with the retry script

    with agent.override(model=FunctionModel(respond)):
        result = agent.run_sync("analyse", deps=conn)

    assert "Recovered" in result.output
    assert attempts["n"] == 3, "the model should have been given a chance to fix its SQL"


def test_retry_budget_allows_more_than_one_correction():
    """pydantic-ai defaults to 1 retry; one typo would otherwise kill a paid run."""
    assert core.TOOL_RETRIES >= 3


# --------------------------------------------------------------------------
# ToolError -> ModelRetry
# --------------------------------------------------------------------------

def test_bad_sql_becomes_model_retry_not_a_crash(conn):
    """A malformed query is a correction the model can act on, not a dead run."""
    ctx = RunContext(deps=conn, model=TestModel(), usage=None)
    with pytest.raises(ModelRetry):
        core.run_query(ctx, "DROP TABLE lifts")


def test_bad_granularity_becomes_model_retry(conn):
    ctx = RunContext(deps=conn, model=TestModel(), usage=None)
    with pytest.raises(ModelRetry):
        core.exercise_progression(ctx, "Incline Bench Press", granularity="fortnight")


def test_valid_tool_call_returns_data(conn):
    ctx = RunContext(deps=conn, model=TestModel(), usage=None)
    result = core.run_query(ctx, "SELECT COUNT(*) FROM lifts")
    assert result["rows"][0][0] > 0


# --------------------------------------------------------------------------
# Cost ceiling
# --------------------------------------------------------------------------

def test_tool_call_limit_is_enforced(agent, conn):
    """An agent that keeps calling tools must be stopped, not left to run up a bill."""
    from pydantic_ai.exceptions import UsageLimitExceeded

    with agent.override(model=TestModel(call_tools="all")):
        with pytest.raises(UsageLimitExceeded):
            agent.run_sync("analyse", deps=conn,
                           usage_limits=UsageLimits(tool_calls_limit=1))


def test_configured_limits_are_bounded():
    assert core.USAGE_LIMITS.cost_limit == core.MAX_COST_USD
    assert core.USAGE_LIMITS.tool_calls_limit == core.MAX_TOOL_CALLS
    assert 0 < core.MAX_COST_USD <= 2.00, "a per-analysis cap this high needs justifying"


# --------------------------------------------------------------------------
# Model settings — the parameters that 400 if wrong
# --------------------------------------------------------------------------

def test_settings_use_adaptive_thinking_and_no_sampling_params():
    settings = core.model_settings()
    assert settings["anthropic_thinking"] == {"type": "adaptive"}
    # budget_tokens and sampling params are removed on this model family; sending
    # any of them is a 400. ModelSettings is a total=False TypedDict, so absence
    # is what keeps them off the wire.
    for removed in ("temperature", "top_p", "top_k"):
        assert removed not in settings
    assert "budget_tokens" not in settings


def test_settings_declare_the_task_budget_beta():
    """anthropic_task_budget without its beta header is rejected."""
    settings = core.model_settings()
    assert settings["anthropic_task_budget"]["type"] == "tokens"
    assert core.TASK_BUDGETS_BETA in settings["anthropic_betas"]


def test_settings_cache_the_globally_shared_prefix():
    settings = core.model_settings()
    assert settings["anthropic_cache_instructions"] is True
    assert settings["anthropic_cache_tool_definitions"] is True


def test_model_id_is_undated():
    """Opus 5 / Fable 5 reject date-suffixed identifiers."""
    from model_config import CLAUDE_FABLE_MODEL, CLAUDE_OPUS_MODEL
    assert CLAUDE_OPUS_MODEL == "claude-opus-5"
    assert CLAUDE_FABLE_MODEL == "claude-fable-5"


def test_new_models_have_pricing_rows():
    """Missing pricing means cost telemetry silently reports zero."""
    from model_config import CLAUDE_FABLE_MODEL, CLAUDE_OPUS_MODEL
    from usage_logger import PRICING
    assert PRICING[CLAUDE_OPUS_MODEL]["input"] == 5.00
    assert PRICING[CLAUDE_FABLE_MODEL]["output"] == 50.00


# --------------------------------------------------------------------------
# Prompt construction
# --------------------------------------------------------------------------

def test_system_prompt_leads_with_the_no_invented_numbers_rule():
    assert "NEVER state a number you did not get back from a tool" in core._SYSTEM_PROMPT


def test_system_prompt_encodes_the_semantics_that_break_the_math():
    prompt = core._SYSTEM_PROMPT
    assert "SET-GROUP" in prompt
    assert "sets * reps * weight" in prompt
    assert "BODYWEIGHT" in prompt


def test_system_prompt_forbids_markdown_the_client_cannot_render():
    assert "NO tables" in core._SYSTEM_PROMPT


def test_prompt_includes_the_digest(conn):
    prompt = core.build_user_prompt(overview(conn))
    assert "Incline Bench Press" in prompt
    assert "movement_type_coverage" in prompt


def test_low_coverage_adds_an_explicit_warning():
    """The data-quality trap: unclassified lifts must not become confident claims."""
    conn = build_db(_payload(classified=False))
    prompt = core.build_user_prompt(overview(conn))
    assert "WARNING" in prompt
    assert "unreliable" in prompt


def test_full_coverage_adds_no_warning(conn):
    assert "WARNING" not in core.build_user_prompt(overview(conn))


def test_non_english_locale_requests_translation(conn):
    prompt = core.build_user_prompt(overview(conn), preferred_language="es-ES")
    assert "Spanish" in prompt and "not English" in prompt


def test_english_locale_adds_no_translation_instruction(conn):
    assert "not English" not in core.build_user_prompt(overview(conn), preferred_language="en")


def test_english_in_a_non_english_region_adds_no_translation_instruction(conn):
    # "en-SE" is an English speaker in Sweden, not a Swedish speaker.
    assert "not English" not in core.build_user_prompt(overview(conn), preferred_language="en-SE")


def test_user_notes_are_included_when_present(conn):
    prompt = core.build_user_prompt(overview(conn), user_notes="recovering from shoulder injury")
    assert "shoulder injury" in prompt


def test_last_report_date_steers_toward_whats_changed(conn):
    prompt = core.build_user_prompt(overview(conn), last_report_date="2026-08-08")
    assert "2026-08-08" in prompt
    assert "changed since then" in prompt


def test_no_last_report_date_adds_no_instruction(conn):
    assert "previous analysis" not in core.build_user_prompt(overview(conn))


# --------------------------------------------------------------------------
# The prompt must stay importable without the agent stack
# --------------------------------------------------------------------------

def test_prompt_module_imports_nothing_heavy():
    """Regression: --dry-run is the free local check, and it broke once because
    prompt assembly lived beside the agent and dragged in pydantic-ai,
    firebase-functions and logfire just to build a string.

    Runs in a subprocess with those packages shadowed by modules that raise on
    import, which is what "not installed" looks like from Python's side.
    """
    import subprocess
    import sys
    import textwrap
    from pathlib import Path

    functions_dir = Path(__file__).resolve().parent.parent
    blocked = functions_dir / "tests" / "_blocked_imports"
    blocked.mkdir(exist_ok=True)
    for name in ("pydantic_ai", "firebase_functions", "logfire", "firebase_admin"):
        (blocked / f"{name}.py").write_text(
            f'raise ModuleNotFoundError("No module named {name}", name="{name}")\n'
        )

    script = textwrap.dedent("""
        import history_analysis_prompt as p
        assert p.build_user_prompt({"movement_type_coverage": {"classified_fraction": 1.0}})
        assert "NEVER state a number" in p._SYSTEM_PROMPT
        print("ok")
    """)
    proc = subprocess.run(
        [sys.executable, "-c", script],
        cwd=functions_dir,
        env={"PATH": "/usr/bin:/bin", "PYTHONPATH": f"{blocked}:{functions_dir}"},
        capture_output=True, text=True,
    )
    assert proc.returncode == 0, (
        "history_analysis_prompt pulled in a dependency it should not need:\n"
        + proc.stderr
    )
    assert "ok" in proc.stdout
