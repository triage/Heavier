"""The exact figures behind the Year in Review.

Every number on a Year in Review slide comes from here, computed over the same
in-memory SQLite the analysis uses (`history_db.build_db`). The model never
produces a figure: it only classifies exercises into muscle groups and writes
the persona (`year_review_core.py`). A keepsake that misstates how much
someone lifted is worse than no keepsake.

Definitions are the analysis tools' own, so the two features never disagree:

- One `lifts` row is a set-group: volume is `sets * reps * weight`.
- `weight = 0` is bodyweight. It counts toward days, sets, and favorites, but
  not toward volume or strength gains.
- A training day is a distinct `day`.
- Estimated 1RM is Epley, `weight * (1 + reps / 30)`.

Weights are whatever unit the payload carries. The iOS client sends kilograms,
the unit Core Data stores, and converts for display — see the API doc.
"""
from __future__ import annotations

import sqlite3
from datetime import date, timedelta
from typing import Any

from history_analysis_tools import _e1rm_sql
from history_db import locked

# How many exercises the favorites and most-improved slides show.
TOP_EXERCISES = 3

# Most-improved needs a real before and after. Below this many sessions, or a
# span shorter than this, a "gain" is noise from one good day.
MIN_IMPROVEMENT_SESSIONS = 4
MIN_IMPROVEMENT_SPAN_DAYS = 28

# The before and after are each the best of this many sessions — the first and
# the last — so one off day at either end can't make or break the figure.
IMPROVEMENT_WINDOW_SESSIONS = 2

DAYS_PER_WEEK = 7


def compute_year_stats(conn: sqlite3.Connection, through: str) -> dict[str, Any]:
    """Every exact figure the review shows.

    `conn` must hold only the reviewed year's lifts (`year_review_jobs.lifts_in_year`).
    `through` is the last day the review covers; it bounds the per-week average.
    """
    with locked(conn):
        totals = conn.execute(
            "SELECT COUNT(DISTINCT day) AS training_days,"
            "       MIN(day) AS first_day, MAX(day) AS last_day,"
            "       COUNT(DISTINCT exercise_id) AS exercise_count,"
            "       COALESCE(SUM(sets), 0) AS total_sets,"
            "       COALESCE(SUM(total_reps), 0) AS total_reps,"
            "       COALESCE(SUM(volume), 0) AS total_volume"
            " FROM lift_rows"
        ).fetchone()

        if not totals["training_days"]:
            return {"trainingDays": 0}

        days = [row["day"] for row in conn.execute("SELECT DISTINCT day FROM lifts ORDER BY day")]

        return {
            "trainingDays": totals["training_days"],
            "firstDay": totals["first_day"],
            "lastDay": totals["last_day"],
            "averageDaysPerWeek": average_days_per_week(
                totals["training_days"], totals["first_day"], through
            ),
            "exerciseCount": totals["exercise_count"],
            "totalSets": int(totals["total_sets"]),
            "totalReps": int(totals["total_reps"]),
            "totalVolume": round(float(totals["total_volume"]), 1),
            "favoriteExercises": favorite_exercises(conn),
            "mostImproved": most_improved(conn),
            "busiestMonth": busiest_month(conn),
            "longestWeekStreak": longest_week_streak(days),
        }


def average_days_per_week(training_days: int, first_day: str, through: str) -> float:
    """Training days per week, from the first training day of the year to `through`.

    Measured from the first training day rather than 1 January, so someone who
    started in June is credited with the habit they built rather than diluted
    by the months before they had the app.
    """
    start = date.fromisoformat(first_day)
    end = max(date.fromisoformat(through), start)
    weeks = ((end - start).days + 1) / DAYS_PER_WEEK
    # A history spanning less than a week is still at least one week of
    # training; dividing by a fraction would report more days than a week has.
    weeks = max(weeks, 1.0)
    return round(training_days / weeks, 1)


def favorite_exercises(conn: sqlite3.Connection) -> list[dict[str, Any]]:
    """The exercises trained on the most days, then by sets.

    Days rather than volume: volume crowns whichever lift moves the most
    weight (leg press, every time), whereas the one someone keeps coming back
    to is the one they would call their favorite.
    """
    rows = conn.execute(
        "SELECT exercise_id, exercise AS name, COUNT(DISTINCT day) AS days,"
        "       SUM(sets) AS sets"
        " FROM lift_rows GROUP BY exercise_id"
        " ORDER BY days DESC, sets DESC, name ASC LIMIT ?",
        (TOP_EXERCISES,),
    ).fetchall()
    return [
        {"exerciseId": r["exercise_id"], "name": r["name"], "days": r["days"], "sets": int(r["sets"])}
        for r in rows
    ]


def most_improved(conn: sqlite3.Connection) -> list[dict[str, Any]]:
    """The loaded exercises with the biggest estimated-1RM gain over the year.

    Compares the best e1RM of an exercise's first sessions of the year with the
    best of its last ones — where the lifter *ended* the year, not a one-off
    peak in the middle of it. Only gains are reported; this is a celebration.
    """
    per_day = conn.execute(
        f"SELECT exercise_id, exercise AS name, day, MAX({_e1rm_sql()}) AS e1rm"
        " FROM lift_rows WHERE weight > 0"
        " GROUP BY exercise_id, day ORDER BY exercise_id, day"
    ).fetchall()

    by_exercise: dict[str, list[sqlite3.Row]] = {}
    for row in per_day:
        by_exercise.setdefault(row["exercise_id"], []).append(row)

    gains = []
    for exercise_id, sessions in by_exercise.items():
        if len(sessions) < MIN_IMPROVEMENT_SESSIONS:
            continue
        span = (date.fromisoformat(sessions[-1]["day"]) - date.fromisoformat(sessions[0]["day"])).days
        if span < MIN_IMPROVEMENT_SPAN_DAYS:
            continue
        start = max(s["e1rm"] for s in sessions[:IMPROVEMENT_WINDOW_SESSIONS])
        end = max(s["e1rm"] for s in sessions[-IMPROVEMENT_WINDOW_SESSIONS:])
        if start <= 0 or end <= start:
            continue
        gains.append({
            "exerciseId": exercise_id,
            "name": sessions[0]["name"],
            "startEstimatedOneRepMax": round(start, 1),
            "endEstimatedOneRepMax": round(end, 1),
            "fractionGained": round(end / start - 1, 3),
        })

    gains.sort(key=lambda g: (-g["fractionGained"], g["name"]))
    return gains[:TOP_EXERCISES]


def busiest_month(conn: sqlite3.Connection) -> dict[str, int] | None:
    """The month with the most training days; the earlier month wins a tie."""
    row = conn.execute(
        "SELECT CAST(substr(day, 6, 2) AS INTEGER) AS month, COUNT(DISTINCT day) AS days"
        " FROM lifts GROUP BY month ORDER BY days DESC, month ASC LIMIT 1"
    ).fetchone()
    return {"month": row["month"], "days": row["days"]} if row else None


def longest_week_streak(days: list[str]) -> int:
    """The longest run of consecutive Monday-to-Sunday weeks with a workout.

    Weeks, not days: nobody should lift every day, and a streak that a rest
    day breaks celebrates the wrong habit.
    """
    week_starts = sorted({
        (d - timedelta(days=d.weekday())) for d in (date.fromisoformat(day) for day in days)
    })
    longest = current = 0
    previous: date | None = None
    for week in week_starts:
        current = current + 1 if previous and (week - previous).days == DAYS_PER_WEEK else 1
        longest = max(longest, current)
        previous = week
    return longest


def exercise_sets(conn: sqlite3.Connection) -> list[dict[str, Any]]:
    """Every exercise trained this year with its set count, most sets first.

    The model classifies these into muscle groups; the set counts weight the
    breakdown and tell it which exercises matter most if it must prioritise.
    """
    with locked(conn):
        rows = conn.execute(
            "SELECT exercise_id, exercise AS name, movement_type, SUM(sets) AS sets"
            " FROM lift_rows GROUP BY exercise_id ORDER BY sets DESC, name ASC"
        ).fetchall()
    return [
        {"id": r["exercise_id"], "name": r["name"], "movementType": r["movement_type"],
         "sets": int(r["sets"])}
        for r in rows
    ]


def muscle_group_breakdown(
    exercises: list[dict[str, Any]],
    groups_by_id: dict[str, str],
    fallback_group: str,
) -> list[dict[str, Any]]:
    """Share of the year's sets per muscle group, largest first.

    Weighted by sets rather than volume so bodyweight work — most core
    training — counts, and so a heavy leg day doesn't drown out everything
    else. Exercises the model didn't classify fall into `fallback_group`.
    Fractions sum to 1 before rounding.
    """
    totals: dict[str, int] = {}
    for exercise in exercises:
        group = groups_by_id.get(exercise["id"], fallback_group)
        totals[group] = totals.get(group, 0) + exercise["sets"]

    all_sets = sum(totals.values())
    if all_sets == 0:
        return []
    breakdown = [
        {"muscleGroup": group, "sets": sets, "fraction": round(sets / all_sets, 3)}
        for group, sets in totals.items() if sets > 0
    ]
    breakdown.sort(key=lambda g: (-g["sets"], g["muscleGroup"]))
    return breakdown
