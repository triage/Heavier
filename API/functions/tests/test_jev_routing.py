"""Unit tests for the Jev path of the movement type functions.

Covers flag routing, the Claude fallback on Jev failure, the questions each
Jev agent's output type turns into, and how Jev's typed answers are turned
into the existing wire responses. No network: Jev runs through the real
pydantic-ai TypeSafe model, with only the SDK's `system_one` request faked;
Claude is patched out.
"""
import json
from datetime import date, timedelta
from unittest.mock import AsyncMock, patch

import pytest
from typesafe_sdk import AsyncTypeSafeClient, Choice, Noul, SystemOneResponse

import exercise_resolve_movement_type as ermt
import jev_client
import movement_type_recommendation_core as mtr


@pytest.fixture(autouse=True)
def _jev_api_key():
    with patch.object(jev_client, "_api_key", return_value="test-typesafe-key"):
        yield


def _response(answers: dict) -> SystemOneResponse:
    return SystemOneResponse.model_validate({
        "model": "jev-test",
        "usage": {"input_tokens": 10, "output_tokens": 1},
        "answers": answers,
    })


def _choice_response(choice: str, confidence: float) -> SystemOneResponse:
    others = [o for o in ("push", "pull", "legs", "core", "unknown") if o != choice]
    probabilities = {choice: 0.6, **{o: 0.1 for o in others}}
    return _response({"movement_type": {
        "type": "choice", "choice": choice, "confidence": confidence, "probabilities": probabilities,
    }})


def _noul_response(**probabilities: float) -> SystemOneResponse:
    return _response({name: {"type": "noul", "noul": p} for name, p in probabilities.items()})


SPLIT_OPTIONS = ("push", "pull", "legs", "no_pattern")


def _split_answer(choice: str = "no_pattern", confidence: float = 0.9) -> dict:
    """A `next_in_split` pick-one answer: `confidence` on `choice`, the rest spread evenly."""
    others = [o for o in SPLIT_OPTIONS if o != choice]
    probabilities = {choice: confidence, **{o: (1 - confidence) / len(others) for o in others}}
    return {"type": "choice", "choice": choice, "confidence": confidence, "probabilities": probabilities}


def _recommendation_response(
    split: dict | None = None, **probabilities: float,
) -> SystemOneResponse:
    """Jev's answers for movement_type_recommendation: the split pick plus one noul per type."""
    answers = {name: {"type": "noul", "noul": p} for name, p in probabilities.items()}
    answers["next_in_split"] = split or _split_answer()
    return _response(answers)


def _jev(**kwargs):
    """Fake the Jev request itself; everything above it (pydantic-ai) is real."""
    return patch.object(AsyncTypeSafeClient, "system_one", new_callable=AsyncMock, **kwargs)


# --- exercise_resolve_movement_type ------------------------------------------


def test_movement_type_uses_claude_when_flag_off():
    with patch.object(ermt, "use_jev", return_value=False), \
            _jev() as ask, \
            patch.object(ermt, "_resolve_with_claude", return_value={"movement_type": "legs"}):
        assert ermt.resolve_movement_type("deadlift") == {"movement_type": "legs"}
    ask.assert_not_called()


def test_movement_type_uses_jev_when_flag_on():
    with patch.object(ermt, "use_jev", return_value=True), \
            _jev(return_value=_choice_response("push", 0.9)), \
            patch.object(ermt, "_resolve_with_claude") as claude:
        assert ermt.resolve_movement_type("bench press") == {"movement_type": "push"}
    claude.assert_not_called()


def test_movement_type_low_confidence_reports_unknown():
    low = ermt.Constants.MIN_CONFIDENCE / 2
    with patch.object(ermt, "use_jev", return_value=True), \
            _jev(return_value=_choice_response("pull", low)):
        assert ermt.resolve_movement_type("thing") == {"movement_type": ermt.UNKNOWN_MOVEMENT_TYPE}


def test_movement_type_falls_back_to_claude_when_jev_fails():
    with patch.object(ermt, "use_jev", return_value=True), \
            _jev(side_effect=TimeoutError("jev down")), \
            patch.object(ermt, "log_exception") as log, \
            patch.object(ermt, "_resolve_with_claude", return_value={"movement_type": "core"}):
        assert ermt.resolve_movement_type("ab crunch") == {"movement_type": "core"}
    log.assert_called_once()
    assert log.call_args.kwargs["severity"] == "WARNING"


def test_movement_type_jev_options_cover_the_wire_values():
    assert {m.value for m in ermt.JevMovementType} == {"push", "pull", "legs", "core", "unknown"}


def test_movement_type_asks_one_choice_with_described_options():
    with patch.object(ermt, "use_jev", return_value=True), \
            _jev(return_value=_choice_response("legs", 0.9)) as ask:
        ermt.resolve_movement_type("Kreuzheben")
    ask.assert_awaited_once()
    state, questions = ask.await_args.args
    # The exercise name is the text Jev judges, labelled so Jev knows what it is.
    assert json.loads(state) == {"exercise_name": "Kreuzheben"}
    assert set(questions) == {"movement_type"}
    question = questions["movement_type"]
    assert isinstance(question, Choice)
    criteria = question.criteria
    assert set(criteria) == {"push", "pull", "legs", "core", "unknown"}
    # Member docstrings reach Jev as each option's criteria.
    assert "deadlift" in criteria["legs"]


# --- movement_type_recommendation --------------------------------------------


def test_recommendation_uses_claude_when_flag_off():
    with patch.object(mtr, "use_jev", return_value=False), \
            _jev() as ask, \
            patch.object(mtr, "_recommend_with_claude", return_value=["legs"]):
        assert mtr.get_movement_type_recommendation([]) == ["legs"]
    ask.assert_not_called()


TODAY = date(2026, 9, 22)


def _entry(days_ago: int, movement_types: list[str]) -> dict:
    return {
        "date": (TODAY - timedelta(days=days_ago)).strftime("%Y-%m-%d"),
        "movementTypes": movement_types,
    }


def _recommend(history: list[dict], split: dict | None = None, **probabilities: float) -> list[str]:
    """Recommend with Jev faked. With no `split`, Jev sees no pattern, so rest ranks."""
    with patch.object(mtr, "use_jev", return_value=True), \
            _jev(return_value=_recommendation_response(split, **probabilities)):
        return mtr.get_movement_type_recommendation(history, today=TODAY)


ROTATION = [_entry(1, ["pull", "core"]), _entry(2, ["push"]), _entry(3, ["legs"])]


def test_recommendation_picks_longest_rested_suitable_type():
    # No clear split: Jev rates push most suitable, but legs has rested longest — code decides.
    assert _recommend(ROTATION, push=0.95, pull=0.1, legs=0.6, core=0.1) == ["legs"]


# Push, legs, pull, legs with rest days, ending on pull two days ago: legs is
# next in the user's split, while push has rested longer.
LEGS_PRIORITY_SPLIT = [
    _entry(2, ["pull", "core"]),
    _entry(3, ["legs"]),
    _entry(4, ["push"]),
    _entry(6, ["legs"]),
    _entry(7, ["pull"]),
    _entry(8, ["legs"]),
    _entry(9, ["push"]),
]


# Push, legs, legs, pull: no alternation the code detects, so only Jev's read
# of the split can put legs ahead of the longer-rested push.
NO_DETECTED_SPLIT = [
    _entry(2, ["pull"]),
    _entry(3, ["legs"]),
    _entry(4, ["legs"]),
    _entry(6, ["push"]),
]


def test_recommendation_follows_a_confident_split_over_longest_rested():
    result = _recommend(
        NO_DETECTED_SPLIT, split=_split_answer("legs", 0.8),
        push=0.9, pull=0.3, legs=0.8, core=0.1,
    )
    assert result == ["legs"]


def test_recommendation_ignores_an_unconfident_split_pick():
    # Below SPLIT_MIN_CONFIDENCE the pick is noise; longest-rested (push) leads.
    low = mtr.Constants.SPLIT_MIN_CONFIDENCE / 2
    result = _recommend(
        NO_DETECTED_SPLIT, split=_split_answer("legs", low),
        push=0.9, pull=0.3, legs=0.8, core=0.1,
    )
    assert result == ["push"]


def test_recommendation_ignores_split_when_jev_sees_no_pattern():
    result = _recommend(
        NO_DETECTED_SPLIT, split=_split_answer("no_pattern", 0.9),
        push=0.9, pull=0.3, legs=0.8, core=0.1,
    )
    assert result == ["push"]


def test_recommendation_follows_a_detected_split_when_jev_sees_no_pattern():
    # The code reads [push|pull], legs from the history, whatever Jev says.
    result = _recommend(
        LEGS_PRIORITY_SPLIT, split=_split_answer("no_pattern", 0.9),
        push=0.9, pull=0.3, legs=0.8, core=0.1,
    )
    assert result == ["legs"]


def test_recommendation_detected_split_beats_jevs_own_split_pick():
    result = _recommend(
        LEGS_PRIORITY_SPLIT, split=_split_answer("push", 0.9),
        push=0.9, pull=0.3, legs=0.8, core=0.1,
    )
    assert result == ["legs"]


def test_recommendation_takes_next_likeliest_in_split_when_the_pick_is_unsuitable():
    # Legs is next but not recovered (e.g. sore); the split's second choice,
    # pull, beats the longer-rested push.
    split = {
        "type": "choice", "choice": "legs", "confidence": 0.6,
        "probabilities": {"legs": 0.6, "pull": 0.3, "push": 0.05, "no_pattern": 0.05},
    }
    result = _recommend(LEGS_PRIORITY_SPLIT, split=split, push=0.9, pull=0.9, legs=0.1, core=0.1)
    assert result == ["pull"]


def test_recommendation_never_follows_the_split_into_a_type_trained_today():
    history = [_entry(0, ["legs"]), _entry(2, ["pull"]), _entry(3, ["legs"]), _entry(4, ["push"])]
    result = _recommend(
        history, split=_split_answer("legs", 0.9), push=0.9, pull=0.9, legs=0.99, core=0.1,
    )
    assert result == ["push"]


def test_recommendation_skips_unsuitable_longest_rested_type():
    # e.g. user notes rule legs out: the next-longest-rested suitable type wins.
    assert _recommend(ROTATION, push=0.9, pull=0.1, legs=0.1, core=0.1) == ["push"]


def test_recommendation_adds_core_when_suitable():
    history = [_entry(1, ["pull"]), _entry(2, ["push"]), _entry(3, ["legs", "core"])]
    assert _recommend(history, push=0.2, pull=0.1, legs=0.9, core=0.8) == ["legs", "core"]


def test_recommendation_never_repeats_a_type_trained_today():
    history = [_entry(0, ["legs"]), _entry(2, ["push"])]
    # Even a confident "yes" for legs is overruled by the trained-today rule.
    result = _recommend(history, push=0.9, pull=0.9, legs=0.99, core=0.1)
    assert "legs" not in result
    assert result == ["pull"]  # never trained, so ranked above push


def test_recommendation_never_empty_when_nothing_is_suitable():
    # All equally unsuitable: ties go to the longest-rested.
    assert _recommend(ROTATION, push=0.1, pull=0.1, legs=0.1, core=0.1) == ["legs"]


def test_fallback_does_not_override_what_the_notes_ruled_out():
    # Legs rested longest but Jev all but ruled it out (e.g. "no legs, knee
    # injury"); push/pull are only borderline. The fallback picks by score.
    assert _recommend(ROTATION, push=0.4, pull=0.2, legs=0.01, core=0.1) == ["push"]


def test_fallback_does_not_recommend_core_alone_when_a_primary_remains():
    history = [_entry(1, ["pull"]), _entry(2, ["push"]), _entry(3, ["legs"])]
    # Core was never trained and scores highest, but core alone isn't a workout.
    assert _recommend(history, push=0.3, pull=0.1, legs=0.2, core=0.45) == ["push"]


def test_negative_days_ago_counts_as_trained_today():
    # A user ahead of UTC logs legs dated the server's "tomorrow".
    history = [_entry(-1, ["legs"]), _entry(2, ["push"]), _entry(3, ["pull"])]
    result = _recommend(history, push=0.9, pull=0.9, legs=0.99, core=0.1)
    assert "legs" not in result
    assert result == ["pull"]


def test_days_since_last_trained_uses_most_recent_session():
    transformed = [
        {"dayIndex": 0, "daysAgo": 8, "movementTypes": ["legs"]},
        {"dayIndex": 1, "daysAgo": 3, "movementTypes": ["legs", "core"]},
    ]
    assert mtr._days_since_last_trained(transformed) == {
        "push": None, "pull": None, "legs": 3, "core": 3,
    }


def test_token_exercise_does_not_count_as_trained():
    # 4 push + 1 pull two days ago is a push day; pull (exactly 0.2) still due.
    history = [_entry(1, ["legs"]), _entry(2, ["push"] * 4 + ["pull"])]
    assert _recommend(history, push=0.9, pull=0.9, legs=0.1, core=0.1) == ["pull"]


def test_summarize_day_threshold_is_strictly_above_the_share():
    four_to_one = mtr._summarize_day(["push"] * 4 + ["pull"])
    assert four_to_one["movementTypes"] == ["push"]
    assert four_to_one["volumeShare"] == {"push": 0.8, "pull": 0.2}
    three_to_one = mtr._summarize_day(["push"] * 3 + ["pull"])
    assert three_to_one["movementTypes"] == ["push", "pull"]


def test_summarize_day_core_counts_whenever_present_and_is_outside_shares():
    day = mtr._summarize_day(["push"] * 6 + ["core"] + ["pull"] * 2 + ["unknown"])
    # Core doesn't dilute the primary shares: pull is 2/8, not 2/9.
    assert day["volumeShare"] == {"push": 0.75, "pull": 0.25}
    assert day["movementTypes"] == ["push", "pull", "core"]
    assert day["volumeCounts"] == {"push": 6, "pull": 2, "core": 1}


def test_summarize_day_core_only_and_unknown_only_days():
    assert mtr._summarize_day(["core", "core"])["movementTypes"] == ["core"]
    # A day of nothing recognisable is dropped from the history.
    history = [_entry(1, ["unknown"]), _entry(3, ["legs"])]
    transformed = mtr._transform_to_day_index(history, TODAY)
    assert [e["daysAgo"] for e in transformed] == [3]


def test_equally_rested_types_prefer_the_lower_volume_one():
    # Push and pull both last trained 2 days ago; push had far more volume
    # across the window, so pull wins the tie (not MOVEMENT_TYPES order).
    history = [
        _entry(1, ["legs"]),
        _entry(2, ["push"] * 3 + ["pull"] * 2),
        _entry(5, ["push"] * 4),
    ]
    assert _recommend(history, push=0.9, pull=0.9, legs=0.1, core=0.1) == ["pull"]


def test_sets_by_movement_type_outweighs_lift_entries():
    # Two push exercises at 5 sets each and two pull exercises at 1 set each:
    # by lifts it's 50/50, by sets pull is only 2/12 and isn't counted.
    history = [{
        "date": (TODAY - timedelta(days=2)).strftime("%Y-%m-%d"),
        "movementTypes": ["push", "push", "pull", "pull"],
        "setsByMovementType": {"push": 10, "pull": 2},
    }]
    day = mtr._transform_to_day_index(history, TODAY)[0]
    assert day["movementTypes"] == ["push"]
    assert day["volumeShare"] == {"push": 0.83, "pull": 0.17}


def test_invalid_sets_fall_back_to_counting_lifts():
    for sets in ({}, {"push": 0}, {"push": "3", "unknown": 4}, {"push": True}, None, [1]):
        day = mtr._summarize_day(["push"] * 4 + ["pull"], sets)
        assert day["volumeCounts"] == {"push": 4, "pull": 1}, sets


def test_models_do_not_see_internal_lift_counts():
    response = _recommendation_response(push=0.9, pull=0.1, legs=0.1, core=0.1)
    with patch.object(mtr, "use_jev", return_value=True), \
            _jev(return_value=response) as ask:
        mtr.get_movement_type_recommendation(
            [_entry(1, ["push"] * 4 + ["pull"])], today=TODAY,
        )
    day = json.loads(ask.await_args.args[0])["training_history"][0]
    assert day["movementTypes"] == ["push"]
    assert day["volumeShare"] == {"push": 0.8, "pull": 0.2}
    assert "volumeCounts" not in day


def test_recommendation_asks_split_and_one_noul_per_type_in_a_single_request():
    response = _recommendation_response(push=0.9, pull=0.1, legs=0.1, core=0.1)
    with patch.object(mtr, "use_jev", return_value=True), \
            _jev(return_value=response) as ask:
        mtr.get_movement_type_recommendation(
            [{"date": "2026-09-20", "movementTypes": ["legs"]}],
            user_notes="<sore> shoulders",
        )
    ask.assert_awaited_once()
    state, questions = ask.await_args.args
    assert set(questions) == {*mtr.MOVEMENT_TYPES, "next_in_split"}
    assert all(isinstance(questions[t], Noul) for t in mtr.MOVEMENT_TYPES)
    split = questions["next_in_split"]
    assert isinstance(split, Choice)
    assert set(split.criteria) == set(SPLIT_OPTIONS)
    # The rules travel with every question as shared framing. pydantic-ai
    # decides which key of the question payload carries them ("instructions"
    # before 2.50, "background" since), so check the payload's values rather
    # than pinning the test to one release's key name.
    for question in questions.values():
        assert "\n".join(mtr._JEV_RULES) in question.instructions.values()
    judged = json.loads(state)
    assert judged["user_notes"] == "sore shoulders"
    assert judged["training_history"][0]["movementTypes"] == ["legs"]
    assert set(judged["days_since_last_trained"]) == set(mtr.MOVEMENT_TYPES)


def test_recommendation_falls_back_to_claude_when_jev_fails():
    with patch.object(mtr, "use_jev", return_value=True), \
            _jev(side_effect=RuntimeError("jev down")), \
            patch.object(mtr, "log_exception") as log, \
            patch.object(mtr, "_recommend_with_claude", return_value=["pull"]):
        assert mtr.get_movement_type_recommendation([]) == ["pull"]
    log.assert_called_once()


def test_both_models_see_the_workout_order_oldest_first():
    history = [_entry(1, ["pull", "core"]), _entry(2, ["push"]), _entry(3, ["legs"])]
    response = _recommendation_response(push=0.9, pull=0.1, legs=0.1, core=0.1)
    with patch.object(mtr, "use_jev", return_value=True), \
            _jev(return_value=response) as ask:
        mtr.get_movement_type_recommendation(history, today=TODAY)
    judged = json.loads(ask.await_args.args[0])
    assert judged["workout_order"] == [["legs"], ["push"], ["pull", "core"]]

    transformed = mtr._transform_to_day_index(history, TODAY)
    with patch.object(mtr, "track"), patch.object(mtr, "_AGENT") as agent:
        agent.return_value.run_sync.return_value.output = mtr.MovementRecommendation(movement_types=["legs"])
        assert mtr._recommend_with_claude(transformed, None) == ["legs"]
    prompt = agent.return_value.run_sync.call_args.args[0]
    assert "legs → push → pull+core" in prompt


# --- alternating split detection ---------------------------------------------


def _alternating_next(movement_types_oldest_first: list[list[str]]) -> str | None:
    """Detect on a history given oldest first, one workout per day."""
    days = len(movement_types_oldest_first)
    history = [_entry(days - i, types) for i, types in enumerate(movement_types_oldest_first)]
    return mtr._alternating_split_next(mtr._transform_to_day_index(history, TODAY))


@pytest.mark.parametrize("history", [
    # [push|pull], legs, ending on push or pull: legs is next.
    [["pull"], ["legs"], ["push"], ["legs"], ["pull"], ["legs"], ["push"]],
    # The shortest stretch that counts.
    [["legs"], ["push"], ["legs"], ["pull"], ["legs"], ["push"]],
    # Core rides along without breaking the pattern, and core-only days are skipped.
    [["legs"], ["pull", "core"], ["legs", "core"], ["core"], ["push"], ["legs"], ["pull", "core"]],
    # Push and pull trained together still alternate with legs.
    [["legs"], ["push", "pull"], ["legs"], ["push", "pull"], ["legs"], ["push"]],
    # Only the recent stretch has to alternate: an older, different split is ignored.
    [["push"], ["push"], ["legs"], ["pull"], ["legs"], ["push"], ["legs"], ["pull"]],
])
def test_alternating_split_detects_legs_next(history):
    assert _alternating_next(history) == "legs"


def test_alternating_split_works_for_any_primary_type():
    assert _alternating_next([["push"], ["legs"], ["push"], ["pull"], ["push"], ["legs"]]) == "push"


@pytest.mark.parametrize("history", [
    # Too short to show a pattern.
    [["legs"], ["push"], ["legs"], ["pull"], ["legs"]],
    # A coincidental short run inside a push, legs, pull, legs split with a
    # swapped day: reads as "push every other workout" for only 5 workouts.
    [["pull"], ["legs"], ["push"], ["legs"], ["push"], ["pull"]],
    # Ends on the alternating type: the next is one of the others, which rest decides.
    [["push"], ["legs"], ["pull"], ["legs"]],
    # An even rotation never repeats a type every other workout.
    [["push"], ["pull"], ["legs"], ["push"], ["pull"], ["legs"]],
    # The pattern broke recently.
    [["push"], ["legs"], ["legs"], ["pull"]],
    # The latest workout included the alternating type.
    [["legs"], ["push"], ["legs"], ["push", "legs"]],
    [],
])
def test_alternating_split_not_detected(history):
    assert _alternating_next(history) is None


def test_claude_prompt_states_the_detected_split():
    transformed = mtr._transform_to_day_index(LEGS_PRIORITY_SPLIT, TODAY)
    with patch.object(mtr, "track"), patch.object(mtr, "_AGENT") as agent:
        agent.return_value.run_sync.return_value.output = mtr.MovementRecommendation(movement_types=["legs"])
        mtr._recommend_with_claude(transformed, None)
    assert "Next in Split: legs" in agent.return_value.run_sync.call_args.args[0]

    transformed = mtr._transform_to_day_index(NO_DETECTED_SPLIT, TODAY)
    with patch.object(mtr, "track"), patch.object(mtr, "_AGENT") as agent:
        agent.return_value.run_sync.return_value.output = mtr.MovementRecommendation(movement_types=["push"])
        mtr._recommend_with_claude(transformed, None)
    assert "Next in Split: not detected" in agent.return_value.run_sync.call_args.args[0]
