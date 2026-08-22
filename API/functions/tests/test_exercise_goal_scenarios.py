"""Structural tests for the shared daily-goal scenario corpus and prompt builder.

These do not hit the API and run on every `pytest` invocation. They exist so a
malformed corpus fails here, in seconds, rather than halfway through a paid
integration run — and so the Swift side can trust the shape it decodes.
"""

import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from exercise_goal_core import build_prompt_parts, build_static_instructions
from scenario_corpus import (
    REQUIRED_SCENARIO_KEYS,
    VALID_GOALS,
    VALID_UNITS,
    check_expectations,
    corpus_path,
    load_corpus,
    load_scenarios,
)

# Set ranges the cloud prompt tells the model never to exceed, per goal. A
# scenario whose bounds allow more sets than this would be asking for an answer
# the prompt forbids.
GOAL_MAX_SETS = {"hypertrophy": 5, "strength": 6, "endurance": 4}


def test_corpus_file_exists():
    assert os.path.exists(corpus_path()), f"Missing corpus at {corpus_path()}"


def test_corpus_has_scenarios():
    assert len(load_scenarios()) > 0


def test_scenario_ids_are_unique():
    ids = [scenario["id"] for scenario in load_scenarios()]
    assert len(ids) == len(set(ids)), f"Duplicate scenario ids: {ids}"


@pytest.mark.parametrize("scenario", load_scenarios(), ids=lambda s: s["id"])
def test_scenario_has_required_keys(scenario):
    missing = REQUIRED_SCENARIO_KEYS - set(scenario)
    assert not missing, f"{scenario.get('id')} missing keys: {sorted(missing)}"


@pytest.mark.parametrize("scenario", load_scenarios(), ids=lambda s: s["id"])
def test_scenario_goal_and_units_are_valid(scenario):
    assert scenario["goal"] in VALID_GOALS
    assert scenario["units"] in VALID_UNITS


@pytest.mark.parametrize("scenario", load_scenarios(), ids=lambda s: s["id"])
def test_total_sets_matches_entries(scenario):
    for day in scenario["lifts"]:
        expected = sum(entry["sets"] for entry in day["lifts"])
        assert day["total_sets"] == expected, (
            f"{scenario['id']} {day['date']}: total_sets {day['total_sets']} != {expected}"
        )


@pytest.mark.parametrize("scenario", load_scenarios(), ids=lambda s: s["id"])
def test_sessions_are_newest_first(scenario):
    dates = [day["date"] for day in scenario["lifts"]]
    assert dates == sorted(dates, reverse=True), (
        f"{scenario['id']} sessions out of order: {dates}"
    )


@pytest.mark.parametrize("scenario", load_scenarios(), ids=lambda s: s["id"])
def test_entries_within_a_session_are_heaviest_first(scenario):
    """Matches the ordering `RecommendedLiftService.history(from:)` produces, so
    the top set of a session is always the first entry on both sides."""
    for day in scenario["lifts"]:
        weights = [entry["weight"] for entry in day["lifts"]]
        assert weights == sorted(weights, reverse=True), (
            f"{scenario['id']} {day['date']} entries out of order: {weights}"
        )


@pytest.mark.parametrize("scenario", load_scenarios(), ids=lambda s: s["id"])
def test_expectation_bounds_are_coherent(scenario):
    for field, bounds in scenario["expect"].items():
        if field == "change_in":
            assert bounds, f"{scenario['id']} change_in is empty"
            continue
        assert bounds["min"] <= bounds["max"], (
            f"{scenario['id']} {field}: min {bounds['min']} > max {bounds['max']}"
        )


@pytest.mark.parametrize("scenario", load_scenarios(), ids=lambda s: s["id"])
def test_set_expectations_respect_the_goals_ceiling(scenario):
    """A scenario must not expect more sets than the prompt permits for its goal."""
    ceiling = GOAL_MAX_SETS[scenario["goal"]]
    assert scenario["expect"]["sets"]["max"] <= ceiling, (
        f"{scenario['id']} allows {scenario['expect']['sets']['max']} sets, "
        f"but {scenario['goal']} caps at {ceiling}"
    )


def test_check_expectations_accepts_an_in_bounds_answer():
    scenario = {
        "expect": {
            "weight": {"min": 135, "max": 155},
            "reps": {"min": 6, "max": 12},
            "sets": {"min": 3, "max": 5},
        }
    }
    result = {"weight": 140, "reps": 10, "sets": 3, "reason": "Add 5 lb."}
    assert check_expectations(scenario, result) == []


def test_check_expectations_flags_every_out_of_bounds_field():
    scenario = {
        "expect": {
            "weight": {"min": 135, "max": 155},
            "reps": {"min": 6, "max": 12},
            "sets": {"min": 3, "max": 5},
        }
    }
    result = {"weight": 400, "reps": 2, "sets": 9, "reason": "Go heavy."}
    violations = check_expectations(scenario, result)
    assert len(violations) == 3, violations
    assert any("weight" in v for v in violations)
    assert any("reps" in v for v in violations)
    assert any("sets" in v for v in violations)


def test_check_expectations_flags_a_missing_reason():
    scenario = {"expect": {}}
    assert check_expectations(scenario, {"weight": 100, "reps": 8, "sets": 3}) == [
        "reason missing or empty"
    ]
    assert check_expectations(
        scenario, {"weight": 100, "reps": 8, "sets": 3, "reason": "   "}
    ) == ["reason missing or empty"]


def test_check_expectations_flags_a_missing_field():
    scenario = {"expect": {"reps": {"min": 6, "max": 12}}}
    violations = check_expectations(scenario, {"reps": 8, "sets": 3, "reason": "ok"})
    assert violations == ["weight missing"]


def test_check_expectations_flags_change_outside_the_allowed_set():
    scenario = {"expect": {"change_in": ["maintain", "weight_increase"]}}
    result = {
        "weight": 100,
        "reps": 8,
        "sets": 3,
        "change": "weight_decrease",
        "reason": "ok",
    }
    violations = check_expectations(scenario, result)
    assert violations == ["change 'weight_decrease' not in ['maintain', 'weight_increase']"]


# --- Prompt builder -------------------------------------------------------


def test_static_instructions_differ_per_goal():
    rendered = {goal: build_static_instructions(goal) for goal in VALID_GOALS}
    assert len(set(rendered.values())) == len(VALID_GOALS)


def test_static_instructions_are_stable_for_the_same_goal():
    """The static block is the prompt-caching breakpoint: identical input must
    produce identical bytes or every request misses the cache."""
    assert build_static_instructions("strength") == build_static_instructions("strength")


def test_prompt_parts_place_a_cache_point_between_static_and_dynamic():
    scenario = load_scenarios()[0]
    parts = build_prompt_parts(scenario["lifts"], goal=scenario["goal"])

    assert len(parts) == 3
    assert isinstance(parts[0], str)
    assert isinstance(parts[2], str)
    assert type(parts[1]).__name__ == "CachePoint"
    assert parts[0] == build_static_instructions(scenario["goal"])


def test_prompt_parts_carry_the_lift_history():
    scenario = load_scenarios()[0]
    parts = build_prompt_parts(scenario["lifts"], goal=scenario["goal"])
    assert scenario["lifts"][0]["date"] in parts[2]


def test_prompt_parts_request_a_translation_only_for_other_languages():
    lifts = load_scenarios()[0]["lifts"]
    assert "must be in" not in build_prompt_parts(lifts, preferred_language="en")[2]
    assert "must be in" not in build_prompt_parts(lifts, preferred_language="")[2]
    assert "must be in fr-FR" in build_prompt_parts(lifts, preferred_language="fr-FR")[2]


def test_corpus_version_is_recorded():
    assert load_corpus().get("version"), "Corpus needs a version for report headers"
