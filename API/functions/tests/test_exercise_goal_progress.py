"""exercise_goal's optional `todayLifts` → `progress`.

Newer apps send today's lifts with the goal request so they don't need a
second round trip to lift_goal_progress. Older apps don't send it and must get
the response exactly as before.
"""
from conftest import use_real_firebase_modules

# Bind the real firebase modules rather than mocking them: test modules that
# replace `sys.modules` entries leak into every module collected after them.
use_real_firebase_modules()

import exercise_goal
from exercise_goal import ExerciseGoalOutput, _today_progress

GOAL_OUTPUT = ExerciseGoalOutput(weight=185, reps=8, sets=3, change="maintain", reason="Repeat")


def test_without_today_lifts_there_is_no_progress():
    # Older apps don't send todayLifts: no `progress` key is added to the response
    assert _today_progress(GOAL_OUTPUT, None) is None


def test_today_lifts_add_progress():
    progress = _today_progress(GOAL_OUTPUT, [
        {"weight": 185, "reps": 8, "sets": 1},
        {"weight": 185, "reps": 6, "sets": 1},
    ])
    assert progress["adjusted"] is True
    assert progress["goal"] == {"weight": 185, "reps": 6, "sets": 3}
    assert progress["setsRemaining"] == 1


def test_incomplete_goal_has_no_progress():
    assert _today_progress(ExerciseGoalOutput(weight=None, reps=8, sets=3), []) is None


def test_bad_today_lifts_never_fail_the_goal(monkeypatch):
    logged = []
    monkeypatch.setattr(exercise_goal, "log_exception", lambda *a, **k: logged.append(a))
    assert _today_progress(GOAL_OUTPUT, [{"weight": "heavy"}]) is None
    assert _today_progress(GOAL_OUTPUT, "not a list") is None
    assert len(logged) == 2
