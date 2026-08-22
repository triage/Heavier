"""Integration tests for exercise_goal.

These hit the real Anthropic API and require ANTHROPIC_API_KEY env var.

Run with:  ANTHROPIC_API_KEY=sk-... pytest -m integration
Skip with: pytest -m "not integration"

Every scenario comes from `Fixtures/exercise_goal_scenarios.json`, the same
corpus the Swift tests in `OverloadTests` feed to Apple's on-device model. Set
EXERCISE_GOAL_REPORT to have this run write a report of what the cloud
recommended:

    ANTHROPIC_API_KEY=sk-... EXERCISE_GOAL_REPORT=/tmp/cloud.json \
        pytest -m integration tests/test_exercise_goal_integration.py

then diff it against the on-device report:

    python scripts/compare_recommended_lift.py /tmp/cloud.json /tmp/on-device.json
"""

import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from exercise_goal_core import get_exercise_goal
from model_config import CLAUDE_SONNET_MODEL
from scenario_corpus import (
    check_expectations,
    load_scenarios,
    report_row,
    scenario_by_id,
    scenario_ids,
    write_report,
)

ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")

pytestmark = pytest.mark.integration

_REPORT_ROWS: list[dict] = []
_RESULTS: dict[str, dict] = {}


def requires_api_key(func):
    """Decorator to skip tests when API key is not available."""
    return pytest.mark.skipif(
        not ANTHROPIC_API_KEY,
        reason="ANTHROPIC_API_KEY environment variable not set"
    )(func)


@pytest.fixture(scope="module", autouse=True)
def emit_report():
    """Write the cloud half of the comparison once the module finishes.

    Rows are collected even when a scenario fails its bounds — a failing run is
    exactly when you want to look at what came back.
    """
    yield
    path = os.environ.get("EXERCISE_GOAL_REPORT")
    if not path or not _REPORT_ROWS:
        return
    write_report(_REPORT_ROWS, path, source="cloud", model=CLAUDE_SONNET_MODEL)
    print(f"\nWrote cloud report ({len(_REPORT_ROWS)} scenarios) to {path}")


def run_scenario(scenario: dict) -> dict:
    """Call the real API for one scenario and record it for the report.

    Memoized per scenario id: several tests assert on the same scenario from
    different angles, and each one should read the same answer rather than
    paying for another call and writing a second row into the report.
    """
    scenario_id = scenario["id"]
    if scenario_id in _RESULTS:
        return _RESULTS[scenario_id]

    try:
        output = get_exercise_goal(
            lifts=scenario["lifts"],
            goal=scenario["goal"],
        ).model_dump()
    except Exception as exc:  # noqa: BLE001 — recorded, then re-raised
        _REPORT_ROWS.append(report_row(scenario, None, error=str(exc)))
        raise

    _RESULTS[scenario_id] = output
    _REPORT_ROWS.append(report_row(scenario, output))
    return output


def validate_structure(scenario: dict, result: dict) -> None:
    """Every response must be renderable by the iOS `RecommendedLiftView`."""
    for field in ("weight", "reps", "sets"):
        assert result.get(field) is not None, f"{scenario['id']}: {field} is null"

    assert result["reps"] > 0, f"{scenario['id']}: reps must be positive"
    assert result["sets"] > 0, f"{scenario['id']}: sets must be positive"
    assert result["weight"] >= 0, f"{scenario['id']}: weight must not be negative"
    assert str(result.get("reason") or "").strip(), f"{scenario['id']}: reason is empty"


@requires_api_key
@pytest.mark.parametrize("scenario_id", scenario_ids())
def test_scenario_recommendation_is_usable_and_in_bounds(scenario_id):
    """Each corpus scenario should come back renderable and inside its bounds."""
    scenario = scenario_by_id(scenario_id)

    result = run_scenario(scenario)

    validate_structure(scenario, result)

    violations = check_expectations(scenario, result)
    assert not violations, (
        f"{scenario_id} ({scenario['intent']})\n"
        f"  got: {result['sets']}x{result['reps']} @ {result['weight']} {scenario['units']}"
        f" ({result.get('change')})\n"
        f"  violations: {violations}"
    )


@requires_api_key
def test_failed_session_does_not_add_weight():
    """When reps fell across sets, the recommendation must not go heavier.

    Stated separately from the corpus bounds because it is the single rule most
    likely to regress, and the assertion reads better as a comparison against
    the history than as a fixed number.
    """
    scenario = scenario_by_id("hypertrophy-reps-dropped-across-sets")
    heaviest = max(
        entry["weight"] for day in scenario["lifts"] for entry in day["lifts"]
    )

    result = run_scenario(scenario)

    assert result["weight"] <= heaviest, (
        f"Added weight after a failed session: {result['weight']} > {heaviest}"
    )


@requires_api_key
def test_clean_progression_does_not_go_backwards():
    """Three sessions of linear progression should not produce a deload."""
    scenario = scenario_by_id("strength-linear-progression")
    most_recent = scenario["lifts"][0]["lifts"][0]["weight"]

    result = run_scenario(scenario)

    assert result["weight"] >= most_recent, (
        f"Deloaded mid-progression: {result['weight']} < {most_recent}"
    )


@requires_api_key
def test_warmup_sets_do_not_anchor_the_recommendation():
    """The lightest set in the history is a warmup and must not drive the answer."""
    scenario = scenario_by_id("warmup-sets-should-be-ignored")
    work_set = scenario["lifts"][0]["lifts"][0]["weight"]
    warmup = min(entry["weight"] for day in scenario["lifts"] for entry in day["lifts"])

    result = run_scenario(scenario)

    assert result["weight"] > warmup * 2, (
        f"Anchored on the {warmup} lb warmup instead of the {work_set} lb work sets: "
        f"{result['weight']}"
    )


@requires_api_key
def test_set_counts_never_exceed_the_goal_ceiling():
    """Across the whole corpus, no answer may exceed its goal's set cap.

    Free in a full run — every scenario has already been called and memoized by
    the parametrized test above.
    """
    ceilings = {"hypertrophy": 5, "strength": 6, "endurance": 4}
    offenders = []

    for scenario in load_scenarios():
        result = run_scenario(scenario)
        ceiling = ceilings[scenario["goal"]]
        if result["sets"] > ceiling:
            offenders.append(
                f"{scenario['id']}: {result['sets']} sets exceeds {scenario['goal']} cap {ceiling}"
            )

    assert not offenders, "\n".join(offenders)


@requires_api_key
def test_reason_is_written_in_the_requested_language():
    """A non-English preferredLanguage must change the language of `reason`.

    Uses Japanese so the assertion can be a script check rather than a guess —
    a French reason would be indistinguishable from English by character set.
    """
    scenario = scenario_by_id("hypertrophy-completed-clean")

    result = get_exercise_goal(
        lifts=scenario["lifts"],
        goal=scenario["goal"],
        preferred_language="ja-JP",
    ).model_dump()

    reason = str(result.get("reason") or "")
    assert reason.strip(), "reason is empty"
    assert not reason.isascii(), f"Expected Japanese, got ASCII: {reason!r}"
