"""Unit tests for lift_goal_progress_core (deterministic; no network)."""
from lift_goal_progress_core import Goal, LiftSet, evaluate_goal_progress, evaluate_goal_progress_payload

# 3 sets of 8 at 185
GOAL = Goal(weight=185, reps=8, sets=3)


def _lift(weight: float, reps: int, sets: int = 1) -> LiftSet:
    return LiftSet(weight=weight, reps=reps, sets=sets)


def _eval(*lifts: LiftSet, goal: Goal = GOAL):
    return evaluate_goal_progress(goal, list(lifts))


# --- On track: the original goal stands ---

def test_no_lifts_keeps_goal():
    result = _eval()
    assert result.status == "not_met"
    assert result.setsRemaining == 3
    assert not result.adjusted


def test_on_track_counts_down_original_goal():
    result = _eval(_lift(185, 8), _lift(185, 8))
    assert result.status == "not_met"
    assert result.setsRemaining == 1
    assert result.goal == GOAL
    assert not result.adjusted


def test_met_and_exceeded():
    assert _eval(_lift(185, 8, sets=3)).status == "met"
    assert _eval(_lift(195, 8, sets=3)).status == "exceeded"
    assert _eval(_lift(185, 8, sets=4)).status == "exceeded"


def test_unit_conversion_noise_is_on_goal():
    result = _eval(_lift(184.2, 8, sets=2), _lift(185.9, 8))
    assert result.status == "met"
    assert not result.adjusted


def test_single_warmup_does_not_adjust():
    result = _eval(_lift(95, 10))
    assert not result.adjusted
    assert result.setsRemaining == 3


def test_ramping_warmups_do_not_adjust():
    # One set at each step on the way up: none is a settled working weight
    result = _eval(_lift(95, 10), _lift(135, 8), _lift(165, 5))
    assert not result.adjusted
    assert result.setsRemaining == 3


def test_repeated_very_light_sets_are_warmups():
    # Well under the working-weight floor, even if repeated
    result = _eval(_lift(45, 10, sets=2))
    assert not result.adjusted


def test_latest_on_goal_after_light_sets_keeps_goal():
    result = _eval(_lift(155, 8, sets=2), _lift(185, 8))
    assert not result.adjusted
    assert result.setsRemaining == 2


# --- Clearly off goal: the goal is adjusted ---

def test_reps_short_at_goal_weight_adjusts_reps():
    result = _eval(_lift(185, 8), _lift(185, 6))
    assert result.adjusted
    assert result.adjustmentReason == "reps_short"
    assert result.goal == Goal(weight=185, reps=6, sets=3)
    # Both sets meet 6 reps at 185
    assert result.countingSets == 2
    assert result.setsRemaining == 1
    assert result.status == "not_met"


def test_reps_short_on_last_set_finishes_adjusted_goal():
    result = _eval(_lift(185, 8, sets=2), _lift(185, 6))
    assert result.adjusted
    assert result.setsRemaining == 0
    assert result.status == "met"


def test_repeated_lighter_weight_adjusts_weight():
    result = _eval(_lift(155, 8, sets=2))
    assert result.adjusted
    assert result.adjustmentReason == "lighter_weight"
    assert result.goal == Goal(weight=155, reps=8, sets=3)
    assert result.setsRemaining == 1


def test_lighter_weight_counted_across_entries():
    result = _eval(_lift(155, 8), _lift(155, 8))
    assert result.adjusted
    assert result.setsRemaining == 1


def test_lighter_weight_with_more_reps_keeps_goal_reps():
    result = _eval(_lift(135, 12, sets=2))
    assert result.goal == Goal(weight=135, reps=8, sets=3)


def test_lighter_and_short():
    result = _eval(_lift(165, 6, sets=2))
    assert result.adjustmentReason == "lighter_weight_reps_short"
    assert result.goal == Goal(weight=165, reps=6, sets=3)
    assert result.setsRemaining == 1


def test_warmups_do_not_count_toward_adjusted_goal():
    result = _eval(_lift(95, 10), _lift(155, 8, sets=2))
    assert result.adjusted
    assert result.countingSets == 2
    assert result.setsRemaining == 1


def test_heavier_but_short_keeps_goal_weight():
    # Went heavier and missed reps: earlier sets at the goal weight still count
    result = _eval(_lift(185, 8), _lift(195, 6))
    assert result.goal == Goal(weight=185, reps=6, sets=3)
    assert result.countingSets == 2


def test_adjusted_goal_is_never_reported_as_exceeded():
    # 4 sets that meet the adjusted 7 reps: more than the goal's 3, but still just "met"
    result = _eval(_lift(185, 8, sets=2), _lift(185, 7, sets=2))
    assert result.adjusted
    assert result.status == "met"


def test_zero_reps_does_not_adjust():
    result = _eval(_lift(185, 0))
    assert not result.adjusted


# --- Bodyweight (goal weight 0) ---

def test_bodyweight_reps_short_adjusts_reps():
    goal = Goal(weight=0, reps=10, sets=3)
    result = _eval(_lift(0, 10), _lift(0, 7), goal=goal)
    assert result.adjusted
    assert result.goal == Goal(weight=0, reps=7, sets=3)
    assert result.setsRemaining == 1


def test_bodyweight_met():
    goal = Goal(weight=0, reps=10, sets=3)
    assert _eval(_lift(0, 10, sets=3), goal=goal).status == "met"


# --- Kilograms work the same as pounds ---

def test_kilograms():
    goal = Goal(weight=80, reps=5, sets=5)
    result = _eval(_lift(70, 5, sets=2), goal=goal)
    assert result.goal == Goal(weight=70, reps=5, sets=5)
    assert result.setsRemaining == 3


def test_wire_contract_keys():
    dumped = _eval(_lift(185, 6)).model_dump()
    assert set(dumped) == {"status", "setsRemaining", "countingSets", "goal", "adjusted", "adjustmentReason"}
    assert set(dumped["goal"]) == {"weight", "reps", "sets"}


# --- Raw request payloads ---

def test_payload_unwraps_protobuf_int_wrappers():
    wrapped = lambda n: {"@type": "type.googleapis.com/google.protobuf.Int64Value", "value": str(n)}
    result = evaluate_goal_progress_payload(
        {"weight": 185.0, "reps": wrapped(8), "sets": wrapped(3)},
        [{"weight": 185.0, "reps": wrapped(8), "sets": wrapped(2)}],
    )
    assert result.setsRemaining == 1


def test_payload_rejects_bad_input():
    import pytest
    from pydantic import ValidationError
    with pytest.raises(ValidationError):
        evaluate_goal_progress_payload({"weight": 185}, [])
    with pytest.raises(TypeError):
        evaluate_goal_progress_payload({"weight": 185, "reps": 8, "sets": 3}, "nope")
