"""Exact figures for the Year in Review.

Every number on a slide comes from these functions, so each one is pinned to a
hand-computed value over a small, fully known history.
"""
from history_db import build_db
from year_review_stats import (
    TOP_EXERCISES,
    average_days_per_week,
    compute_year_stats,
    exercise_sets,
    longest_week_streak,
    most_improved,
    muscle_group_breakdown,
)


def _lift(i: int, exercise: str, day: str, sets: int, reps: int, weight: float) -> dict:
    return {"id": f"l-{i}", "exerciseId": exercise, "day": day, "ts": f"{day}T18:00:00Z",
            "sets": sets, "reps": reps, "weight": weight}


def _payload(lifts: list[dict]) -> dict:
    return {
        "units": "kg",
        "exercises": [
            {"id": "squat", "name": "Sentadilla", "movementType": "legs"},
            {"id": "bench", "name": "Жим лёжа", "movementType": "push"},
            {"id": "pullup", "name": "Klimmzüge", "movementType": "pull"},
            {"id": "row", "name": "Row", "movementType": "pull"},
        ],
        "lifts": lifts,
    }


def _year() -> list[dict]:
    """Squat on four Mondays, 100 -> 120 kg; bench twice; bodyweight pull-ups."""
    return [
        _lift(1, "squat", "2026-01-05", 3, 5, 100.0),
        _lift(2, "bench", "2026-01-05", 3, 8, 60.0),
        _lift(3, "squat", "2026-01-12", 3, 5, 105.0),
        _lift(4, "pullup", "2026-01-12", 3, 10, 0.0),
        _lift(5, "squat", "2026-02-16", 3, 5, 115.0),
        _lift(6, "squat", "2026-02-23", 3, 5, 120.0),
        _lift(7, "bench", "2026-02-23", 3, 8, 60.0),
        _lift(8, "pullup", "2026-02-23", 2, 8, 0.0),
    ]


def test_totals():
    stats = compute_year_stats(build_db(_payload(_year())), through="2026-02-28")

    assert stats["trainingDays"] == 4
    assert stats["firstDay"] == "2026-01-05"
    assert stats["lastDay"] == "2026-02-23"
    assert stats["exerciseCount"] == 3
    assert stats["totalSets"] == 23
    assert stats["totalReps"] == 4 * 15 + 2 * 24 + 30 + 16
    # Bodyweight pull-ups add sets and reps, never volume.
    assert stats["totalVolume"] == 15 * (100 + 105 + 115 + 120) + 2 * 24 * 60


def test_empty_year_reports_zero_days():
    assert compute_year_stats(build_db(_payload([])), through="2026-12-31") == {"trainingDays": 0}


def test_average_days_per_week_counts_from_first_training_day():
    # 14 days, first through the 14th inclusive, is exactly two weeks.
    assert average_days_per_week(6, "2026-06-01", "2026-06-14") == 3.0


def test_average_days_per_week_never_divides_by_less_than_a_week():
    assert average_days_per_week(3, "2026-12-29", "2026-12-31") == 3.0


def test_favorites_rank_by_days_then_sets():
    favorites = compute_year_stats(build_db(_payload(_year())), through="2026-02-28")["favoriteExercises"]

    assert [f["exerciseId"] for f in favorites] == ["squat", "bench", "pullup"]
    assert favorites[0] == {"exerciseId": "squat", "name": "Sentadilla", "days": 4, "sets": 12}
    # bench and pullup both trained on two days; bench wins on sets (6 vs 5).
    assert favorites[1]["sets"] == 6
    assert len(favorites) <= TOP_EXERCISES


def test_most_improved_compares_first_and_last_sessions():
    gains = most_improved(build_db(_payload(_year())))

    assert len(gains) == 1  # bench has too few sessions; pull-ups are bodyweight
    squat = gains[0]
    assert squat["exerciseId"] == "squat"
    # Epley at 5 reps: weight * (1 + 5/30). Best of the first two vs last two.
    assert squat["startEstimatedOneRepMax"] == round(105 * (1 + 5 / 30), 1)
    assert squat["endEstimatedOneRepMax"] == round(120 * (1 + 5 / 30), 1)
    assert squat["fractionGained"] == round(120 / 105 - 1, 3)


def test_most_improved_needs_a_long_enough_span():
    lifts = [_lift(i, "squat", f"2026-03-0{i}", 3, 5, 100.0 + i) for i in range(1, 6)]
    assert most_improved(build_db(_payload(lifts))) == []


def test_most_improved_omits_regressions():
    lifts = [
        _lift(1, "row", "2026-01-01", 3, 8, 80.0),
        _lift(2, "row", "2026-01-15", 3, 8, 80.0),
        _lift(3, "row", "2026-03-01", 3, 8, 70.0),
        _lift(4, "row", "2026-03-15", 3, 8, 70.0),
    ]
    assert most_improved(build_db(_payload(lifts))) == []


def test_busiest_month_prefers_the_earlier_month_on_a_tie():
    stats = compute_year_stats(build_db(_payload(_year())), through="2026-02-28")
    assert stats["busiestMonth"] == {"month": 1, "days": 2}


def test_longest_week_streak_counts_consecutive_calendar_weeks():
    days = [
        "2026-01-05", "2026-01-07",  # week of Jan 5
        "2026-01-12",                # week of Jan 12
        "2026-01-25",                # Sunday — still the week of Jan 19
        "2026-02-09",                # gap
        "2026-02-16",
    ]
    assert longest_week_streak(days) == 3
    assert longest_week_streak([]) == 0


def test_exercise_sets_orders_by_sets():
    conn = build_db(_payload(_year()))
    assert [e["id"] for e in exercise_sets(conn)] == ["squat", "bench", "pullup"]


def test_muscle_group_breakdown_weights_by_sets_and_falls_back():
    exercises = [
        {"id": "squat", "sets": 12},
        {"id": "bench", "sets": 6},
        {"id": "mystery", "sets": 2},
    ]
    breakdown = muscle_group_breakdown(exercises, {"squat": "legs", "bench": "chest"}, "other")

    assert breakdown == [
        {"muscleGroup": "legs", "sets": 12, "fraction": 0.6},
        {"muscleGroup": "chest", "sets": 6, "fraction": 0.3},
        {"muscleGroup": "other", "sets": 2, "fraction": 0.1},
    ]


def test_muscle_group_breakdown_of_nothing_is_empty():
    assert muscle_group_breakdown([], {}, "other") == []
