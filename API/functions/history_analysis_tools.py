"""The agent's query surface over a user's lift history.

Plain functions over a `sqlite3.Connection` — deliberately no pydantic-ai or
Firebase imports, so every one of them is unit-testable without a model, an API
key, or a network. Correctness is won here: the report's credibility rests on
these returning exact values, and a model narrating wrong numbers confidently is
the specific failure this design exists to prevent.

Two definitions are centralized rather than left to ad-hoc SQL, because the
report must use *one* of each throughout:

- **Estimated 1RM** is Epley: `weight * (1 + reps / 30)`. Bodyweight rows
  (`weight = 0`) have no meaningful e1RM and are excluded from strength trends,
  though they still count toward frequency and rep volume.
- **A session** is a distinct `day` value, matching how the app itself buckets
  workouts. There is no Workout entity to appeal to.

Every function returns plain dicts/lists, ready to be serialized compactly into
a tool result.
"""
from __future__ import annotations

import functools
import re
import sqlite3
from typing import Any, Literal

from history_db import MOVEMENT_TYPES, UNKNOWN, locked

# Caps so a single tool result can't blow out the context window it exists to protect.
MAX_QUERY_ROWS = 200
MAX_QUERY_CHARS = 12_000
QUERY_TIMEOUT_INSTRUCTIONS = 1_000_000  # SQLite VM steps before we abort a query

TOP_EXERCISES_IN_OVERVIEW = 15

_SELECT_PREFIX = re.compile(r"^\s*(SELECT|WITH)\b", re.IGNORECASE)
_FORBIDDEN = re.compile(
    r"\b(ATTACH|DETACH|PRAGMA|INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|REPLACE|VACUUM|REINDEX)\b",
    re.IGNORECASE,
)


class ToolError(ValueError):
    """A tool was called with unusable arguments. Returned to the model as text."""


def _serialized(fn):
    """Hold the connection lock for the whole call.

    The model issues tool calls in parallel and the agent runs each on its own
    thread against one shared connection, which `sqlite3` does not tolerate
    however `check_same_thread` is set. Applied as a decorator rather than
    inside each body so a new tool cannot quietly omit it.
    """
    @functools.wraps(fn)
    def wrapper(conn: sqlite3.Connection, *args: Any, **kwargs: Any) -> Any:
        with locked(conn):
            return fn(conn, *args, **kwargs)
    return wrapper


def _e1rm_sql(weight: str = "weight", reps: str = "reps") -> str:
    """Epley, inline. Bodyweight rows collapse to NULL so MAX() skips them."""
    return f"CASE WHEN {weight} > 0 THEN {weight} * (1.0 + {reps} / 30.0) END"


def _weeks_between(first_day: str, last_day: str) -> float:
    from datetime import date

    a = date.fromisoformat(first_day)
    b = date.fromisoformat(last_day)
    return max((b - a).days, 0) / 7.0


# --------------------------------------------------------------------------
# 1. overview — the deterministic seed digest
# --------------------------------------------------------------------------

@_serialized
def overview(conn: sqlite3.Connection) -> dict[str, Any]:
    """A compact, exact orientation of the whole history (~600 tokens serialized).

    Pre-seeded into the agent's first message rather than called as a tool, so
    the model starts oriented instead of spending several turns discovering the
    shape of the data.
    """
    span = conn.execute(
        "SELECT MIN(day) AS first_day, MAX(day) AS last_day, COUNT(*) AS rows,"
        "       COUNT(DISTINCT day) AS sessions FROM lifts"
    ).fetchone()

    if span["rows"] == 0:
        return {"empty": True, "sessions": 0, "set_groups": 0}

    coverage = _movement_type_coverage(conn)

    return {
        "first_day": span["first_day"],
        "last_day": span["last_day"],
        "weeks": round(_weeks_between(span["first_day"], span["last_day"]), 1),
        "sessions": span["sessions"],
        "set_groups": span["rows"],
        "movement_type_coverage": coverage,
        "frequency_per_week": _frequency_windows(conn, span["last_day"]),
        "top_exercises": _top_exercises(conn),
        "plateaus": detect_plateaus(conn),
    }


def _movement_type_coverage(conn: sqlite3.Connection) -> dict[str, Any]:
    """How much of the history is actually classified.

    Surfaced explicitly because an `unknown`-heavy history makes every
    movement-type conclusion unsafe — "your core is lagging" can be an artifact
    of unclassified custom exercises rather than a real training gap. The system
    prompt instructs the model to caveat or omit those conclusions when this is low.
    """
    row = conn.execute(
        "SELECT COUNT(*) AS total,"
        "       SUM(CASE WHEN movement_type = ? THEN 1 ELSE 0 END) AS unknown_rows"
        " FROM lift_rows", (UNKNOWN,)
    ).fetchone()
    total = row["total"] or 0
    unknown_rows = row["unknown_rows"] or 0
    classified = total - unknown_rows
    unclassified_names = [
        r["exercise"] for r in conn.execute(
            "SELECT DISTINCT exercise FROM lift_rows WHERE movement_type = ?"
            " ORDER BY exercise LIMIT 10", (UNKNOWN,)
        )
    ]
    return {
        "classified_set_groups": classified,
        "unknown_set_groups": unknown_rows,
        "classified_fraction": round(classified / total, 3) if total else 0.0,
        "unclassified_exercises": unclassified_names,
    }


def _frequency_windows(conn: sqlite3.Connection, last_day: str) -> dict[str, dict[str, float]]:
    """Sessions/week per movement type over 4 / 12 / 52 week windows and lifetime."""
    from datetime import date, timedelta

    end = date.fromisoformat(last_day)
    out: dict[str, dict[str, float]] = {}
    for label, weeks in (("last_4wk", 4), ("last_12wk", 12), ("last_52wk", 52)):
        start = (end - timedelta(weeks=weeks)).isoformat()
        out[label] = movement_type_frequency(conn, start=start, end=last_day)["per_week"]
    out["lifetime"] = movement_type_frequency(conn)["per_week"]
    return out


def _top_exercises(conn: sqlite3.Connection) -> list[dict[str, Any]]:
    rows = conn.execute(
        """
        SELECT exercise, movement_type,
               COUNT(*) AS set_groups,
               COUNT(DISTINCT day) AS sessions,
               MIN(day) AS first_day, MAX(day) AS last_day,
               MAX({e1rm}) AS best_e1rm
        FROM lift_rows
        GROUP BY exercise, movement_type
        ORDER BY set_groups DESC, exercise ASC
        LIMIT ?
        """.format(e1rm=_e1rm_sql()),
        (TOP_EXERCISES_IN_OVERVIEW,),
    ).fetchall()
    return [
        {
            "exercise": r["exercise"],
            "movement_type": r["movement_type"],
            "sessions": r["sessions"],
            "set_groups": r["set_groups"],
            "first_day": r["first_day"],
            "last_day": r["last_day"],
            "best_e1rm": round(r["best_e1rm"], 1) if r["best_e1rm"] is not None else None,
        }
        for r in rows
    ]


# --------------------------------------------------------------------------
# 2. query — the workhorse
# --------------------------------------------------------------------------

@_serialized
def query(conn: sqlite3.Connection, sql: str) -> dict[str, Any]:
    """Run a read-only SELECT against `lift_rows` / `lifts` / `exercises`.

    The database is already `query_only`, so this cannot mutate state even if
    the checks below were bypassed. They exist to fail loudly and early with a
    message the model can act on, rather than surfacing a SQLite error.
    """
    if not isinstance(sql, str) or not sql.strip():
        raise ToolError("sql must be a non-empty string")
    stripped = sql.strip().rstrip(";")
    if ";" in stripped:
        raise ToolError("only a single statement is allowed")
    if not _SELECT_PREFIX.match(stripped):
        raise ToolError("only SELECT / WITH queries are allowed")
    if _FORBIDDEN.search(stripped):
        raise ToolError("statement contains a forbidden keyword; this database is read-only")

    # Abort a runaway query rather than burning the worker's timeout on it.
    # This mutates connection-level state, which is safe only because
    # @_serialized holds the connection lock for the whole call.
    steps = {"n": 0}

    def _guard() -> int:
        steps["n"] += 1
        return 1 if steps["n"] > QUERY_TIMEOUT_INSTRUCTIONS else 0

    conn.set_progress_handler(_guard, 10_000)
    try:
        cursor = conn.execute(stripped)
        rows = cursor.fetchmany(MAX_QUERY_ROWS + 1)
        columns = [d[0] for d in cursor.description] if cursor.description else []
    except sqlite3.OperationalError as exc:
        raise ToolError(f"SQL error: {exc}")
    finally:
        conn.set_progress_handler(None, 0)

    truncated = len(rows) > MAX_QUERY_ROWS
    rows = rows[:MAX_QUERY_ROWS]
    payload = [list(r) for r in rows]

    # Second cap: a query returning few rows but huge text still can't flood context.
    rendered = 0
    for i, row in enumerate(payload):
        rendered += sum(len(str(v)) for v in row)
        if rendered > MAX_QUERY_CHARS:
            payload = payload[:i]
            truncated = True
            break

    return {
        "columns": columns,
        "rows": payload,
        "row_count": len(payload),
        "truncated": truncated,
    }


# --------------------------------------------------------------------------
# 3. exercise_progression
# --------------------------------------------------------------------------

Granularity = Literal["week", "month", "quarter"]

_BUCKET_SQL = {
    "week":    "strftime('%Y-W%W', day)",
    "month":   "substr(day, 1, 7)",
    "quarter": "substr(day, 1, 4) || '-Q' || CAST((CAST(substr(day, 6, 2) AS INTEGER) + 2) / 3 AS TEXT)",
}


@_serialized
def exercise_progression(
    conn: sqlite3.Connection,
    exercise: str,
    granularity: Granularity = "month",
) -> dict[str, Any]:
    """Best set, estimated 1RM, and volume per period for one exercise.

    Dedicated rather than left to ad-hoc SQL so "best set" and e1RM mean the
    same thing everywhere in the report. Matching on the exercise name is
    case-insensitive because the model is reading names out of other tool
    results and shouldn't have to preserve casing exactly.
    """
    if granularity not in _BUCKET_SQL:
        raise ToolError(f"granularity must be one of {list(_BUCKET_SQL)}")
    if not isinstance(exercise, str) or not exercise.strip():
        raise ToolError("exercise must be a non-empty string")

    bucket = _BUCKET_SQL[granularity]
    rows = conn.execute(
        f"""
        SELECT {bucket} AS period,
               MAX(exercise) AS exercise,
               MIN(day) AS period_start,
               COUNT(DISTINCT day) AS sessions,
               SUM(volume) AS volume,
               SUM(total_reps) AS total_reps,
               MAX({_e1rm_sql()}) AS best_e1rm,
               MAX(weight) AS heaviest_weight
        FROM lift_rows
        WHERE LOWER(exercise) = LOWER(?)
        GROUP BY period
        ORDER BY period_start ASC
        """,
        (exercise.strip(),),
    ).fetchall()

    if not rows:
        return {"exercise": exercise, "found": False, "periods": []}

    periods = []
    for r in rows:
        best = r["best_e1rm"]
        # Report the actual set behind the best e1RM, not just the derived number —
        # "165x8" is verifiable by the user in a way "205.0 e1RM" is not.
        detail = conn.execute(
            f"""
            SELECT weight, reps FROM lift_rows
            WHERE LOWER(exercise) = LOWER(?) AND {bucket} = ? AND weight > 0
            ORDER BY {_e1rm_sql()} DESC LIMIT 1
            """,
            (exercise.strip(), r["period"]),
        ).fetchone()
        periods.append({
            "period": r["period"],
            "sessions": r["sessions"],
            "volume": round(r["volume"], 1),
            "total_reps": r["total_reps"],
            "best_e1rm": round(best, 1) if best is not None else None,
            "best_set": f"{detail['weight']:g}x{detail['reps']}" if detail else "bodyweight",
        })

    rated = [p["best_e1rm"] for p in periods if p["best_e1rm"] is not None]
    return {
        "exercise": rows[0]["exercise"],  # canonical stored casing, not the caller's
        "found": True,
        "granularity": granularity,
        "periods": periods,
        "first_e1rm": rated[0] if rated else None,
        "latest_e1rm": rated[-1] if rated else None,
        "change_pct": round((rated[-1] / rated[0] - 1) * 100, 1) if len(rated) > 1 and rated[0] else None,
    }


# --------------------------------------------------------------------------
# 4. movement_type_frequency
# --------------------------------------------------------------------------

@_serialized
def movement_type_frequency(
    conn: sqlite3.Connection,
    start: str | None = None,
    end: str | None = None,
) -> dict[str, Any]:
    """Sessions per week for each movement type over a date range.

    This is the tool behind claims like "you're only logging push 1x/week". A
    session counts once per movement type per day, so a day with five push
    set-groups is one push session, not five.

    `unknown` is reported separately and **excluded** from the per-type figures,
    so unclassified exercises can't masquerade as a fifth movement type or
    quietly deflate the others.
    """
    clauses, params = [], []
    if start:
        clauses.append("day >= ?")
        params.append(start)
    if end:
        clauses.append("day <= ?")
        params.append(end)
    where = f"WHERE {' AND '.join(clauses)}" if clauses else ""

    span = conn.execute(
        f"SELECT MIN(day) AS a, MAX(day) AS b, COUNT(DISTINCT day) AS sessions FROM lifts {where}",
        params,
    ).fetchone()
    if not span["a"]:
        return {"start": start, "end": end, "weeks": 0.0, "sessions": 0,
                "per_week": {}, "session_days": {}, "unknown_sessions": 0}

    # Anchor the window to the requested range when given, so a sparse tail
    # doesn't inflate frequency by shrinking the denominator.
    first_day = start or span["a"]
    last_day = end or span["b"]
    weeks = max(_weeks_between(first_day, last_day), 1 / 7.0)

    rows = conn.execute(
        f"SELECT movement_type, COUNT(DISTINCT day) AS session_days FROM lift_rows {where}"
        " GROUP BY movement_type",
        params,
    ).fetchall()

    session_days = {r["movement_type"]: r["session_days"] for r in rows}
    per_week = {
        mt: round(session_days.get(mt, 0) / weeks, 2)
        for mt in MOVEMENT_TYPES
    }
    return {
        "start": first_day,
        "end": last_day,
        "weeks": round(weeks, 1),
        "sessions": span["sessions"],
        "per_week": per_week,
        "session_days": {mt: session_days.get(mt, 0) for mt in MOVEMENT_TYPES},
        "unknown_sessions": session_days.get(UNKNOWN, 0),
    }


# --------------------------------------------------------------------------
# 5. detect_plateaus
# --------------------------------------------------------------------------

@_serialized
def detect_plateaus(
    conn: sqlite3.Connection,
    min_weeks: int = 8,
    min_sessions: int = 4,
) -> list[dict[str, Any]]:
    """Exercises whose best estimated 1RM hasn't improved in a long time.

    The most load-bearing claim the report makes, so the definition is fixed and
    testable: for each exercise, find the day of its all-time best e1RM; if the
    user has kept training it for `min_weeks` and `min_sessions` since that day
    without beating it, that's a plateau.

    Bodyweight-only exercises are skipped — an unchanging e1RM of NULL isn't a
    plateau, and progress there shows up as reps, not load.
    """
    if min_weeks < 1 or min_sessions < 1:
        raise ToolError("min_weeks and min_sessions must be >= 1")

    rows = conn.execute(
        f"""
        SELECT exercise, movement_type, day, MAX({_e1rm_sql()}) AS e1rm
        FROM lift_rows
        WHERE weight > 0
        GROUP BY exercise, movement_type, day
        HAVING e1rm IS NOT NULL
        ORDER BY exercise ASC, day ASC
        """
    ).fetchall()

    by_exercise: dict[tuple[str, str], list[sqlite3.Row]] = {}
    for r in rows:
        by_exercise.setdefault((r["exercise"], r["movement_type"]), []).append(r)

    out = []
    for (exercise, movement_type), sessions in by_exercise.items():
        best = max(sessions, key=lambda r: r["e1rm"])
        # Ties go to the earliest occurrence: repeating a best is not progress.
        best_day = next(r["day"] for r in sessions if r["e1rm"] == best["e1rm"])
        since = [r for r in sessions if r["day"] > best_day]
        if not since:
            continue
        weeks_stalled = _weeks_between(best_day, sessions[-1]["day"])
        if weeks_stalled >= min_weeks and len(since) >= min_sessions:
            out.append({
                "exercise": exercise,
                "movement_type": movement_type,
                "best_e1rm": round(best["e1rm"], 1),
                "best_day": best_day,
                "weeks_stalled": round(weeks_stalled, 1),
                "sessions_since": len(since),
                "last_day": sessions[-1]["day"],
            })

    out.sort(key=lambda d: d["weeks_stalled"], reverse=True)
    return out
