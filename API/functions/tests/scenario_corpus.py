"""Loader and shared checks for the cross-platform daily-goal scenario corpus.

The corpus at `Fixtures/exercise_goal_scenarios.json` is read by both the
Python integration tests (which run each scenario through the `exercise_goal`
cloud function) and the Swift tests in `OverloadTests` (which run the same
scenarios through Apple's on-device model). Keeping the expectation checks and
the report shape here means the two sides are graded the same way and their
reports can be diffed directly by `scripts/compare_recommended_lift.py`.
"""
from __future__ import annotations

import json
import os
from datetime import datetime, timezone
from typing import Any, Optional

_THIS_DIR = os.path.dirname(os.path.abspath(__file__))
_REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(_THIS_DIR)))

DEFAULT_CORPUS_PATH = os.path.join(
    _REPO_ROOT, "Fixtures", "exercise_goal_scenarios.json"
)

REQUIRED_SCENARIO_KEYS = {"id", "exercise", "goal", "units", "intent", "lifts", "expect"}
VALID_GOALS = {"hypertrophy", "strength", "endurance"}
VALID_UNITS = {"lb", "kg"}


def corpus_path() -> str:
    """Where to read the corpus from. `EXERCISE_GOAL_SCENARIOS` overrides."""
    return os.environ.get("EXERCISE_GOAL_SCENARIOS", DEFAULT_CORPUS_PATH)


def load_corpus() -> dict:
    with open(corpus_path(), encoding="utf-8") as handle:
        return json.load(handle)


def load_scenarios() -> list[dict]:
    return load_corpus()["scenarios"]


def scenario_ids() -> list[str]:
    return [scenario["id"] for scenario in load_scenarios()]


def scenario_by_id(scenario_id: str) -> dict:
    for scenario in load_scenarios():
        if scenario["id"] == scenario_id:
            return scenario
    raise KeyError(f"No scenario with id {scenario_id!r} in {corpus_path()}")


def check_expectations(scenario: dict, result: dict) -> list[str]:
    """Grade one recommendation against its scenario's bounds.

    Returns a list of human-readable violations — empty means the answer sits
    inside every bound the scenario declares. Structural problems (a missing or
    non-numeric field) are violations too, so a garbled answer is reported
    rather than crashing the comparison.

    Mirrored in Swift by `ScenarioExpectation.violations(for:)`; keep the two
    in step or the reports stop being comparable.
    """
    violations: list[str] = []
    expect = scenario.get("expect", {})

    for field in ("weight", "reps", "sets"):
        value = result.get(field)
        if value is None:
            violations.append(f"{field} missing")
            continue
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            violations.append(f"{field} is not a number: {value!r}")
            continue

        bounds = expect.get(field)
        if not bounds:
            continue
        low, high = bounds.get("min"), bounds.get("max")
        if low is not None and value < low:
            violations.append(f"{field} {_fmt(value)} below min {_fmt(low)}")
        if high is not None and value > high:
            violations.append(f"{field} {_fmt(value)} above max {_fmt(high)}")

    allowed_changes = expect.get("change_in")
    if allowed_changes and result.get("change") not in allowed_changes:
        violations.append(f"change {result.get('change')!r} not in {allowed_changes}")

    reason = result.get("reason")
    if not reason or not str(reason).strip():
        violations.append("reason missing or empty")

    return violations


def report_row(
    scenario: dict,
    result: Optional[dict],
    error: Optional[str] = None,
) -> dict:
    """One row of a comparison report."""
    result = result or {}
    return {
        "id": scenario["id"],
        "exercise": scenario["exercise"],
        "goal": scenario["goal"],
        "units": scenario["units"],
        "weight": result.get("weight"),
        "reps": result.get("reps"),
        "sets": result.get("sets"),
        "change": result.get("change"),
        "reason": result.get("reason"),
        "violations": [] if error else check_expectations(scenario, result),
        "error": error,
    }


def write_report(rows: list[dict], path: str, *, source: str, model: str) -> None:
    """Write a report in the shape `compare_recommended_lift.py` expects."""
    payload = {
        "source": source,
        "model": model,
        "corpus_version": load_corpus().get("version"),
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "results": rows,
    }
    directory = os.path.dirname(os.path.abspath(path))
    if directory:
        os.makedirs(directory, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, indent=2, ensure_ascii=False)
        handle.write("\n")


def _fmt(value: Any) -> str:
    if isinstance(value, float) and value == int(value):
        return str(int(value))
    return str(value)
