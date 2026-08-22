"""Unit tests for the history analysis tool surface.

The fixture plants *exact* values — a 31.0-week plateau and a push frequency of
precisely 1.0 sessions/week — so these tests assert equality rather than ranges.
That's deliberate: the feature's whole claim is supporting evidence, so a tool
that is approximately right is a tool that makes the report a liar.

No model, no API key, no network.
"""
from datetime import date, timedelta

import pytest

from history_db import PayloadError, build_db
from history_analysis_tools import (
    ToolError,
    detect_plateaus,
    exercise_progression,
    movement_type_frequency,
    overview,
    query,
)

# Week 0 Monday. All planted dates are offsets from here.
START = date(2025, 1, 6)
WEEKS = 52

# The plateau is planted at week 20 and runs to week 51:
#   (357 - 140) days / 7 == 31.0 weeks exactly, across 31 later sessions.
PLATEAU_PEAK_WEEK = 20
EXPECTED_STALLED_WEEKS = 31.0
EXPECTED_SESSIONS_SINCE = 31


def _day(week: int, offset: int = 0) -> str:
    return (START + timedelta(weeks=week, days=offset)).isoformat()


def _payload() -> dict:
    """A year of training with deliberately engineered statistics.

    push  1x/week (Mon)   pull 2x/week (Tue, Thu)
    legs  1x/week (Sat)   core every 4th week (Wed)
    """
    exercises = [
        {"id": "e-incline", "name": "Incline Bench Press", "movementType": "push"},
        {"id": "e-row", "name": "Barbell Row", "movementType": "pull"},
        {"id": "e-squat", "name": "Back Squat", "movementType": "legs"},
        {"id": "e-plank", "name": "Hanging Leg Raise", "movementType": "core"},
        # Deliberately unclassified — mirrors a custom exercise whose remote
        # movement-type backfill never ran.
        {"id": "e-mystery", "name": "Cable Thing", "movementType": None},
    ]
    lifts = []
    n = 0

    def add(ex_id: str, day: str, sets: int, reps: int, weight: float) -> None:
        nonlocal n
        n += 1
        lifts.append({
            "id": f"l-{n}", "exerciseId": ex_id, "day": day,
            "ts": f"{day}T18:00:00Z", "sets": sets, "reps": reps,
            "weight": weight, "notes": None,
        })

    for w in range(WEEKS):
        # Incline press: climbs to a peak at week 20, then never beats it again.
        weight = 135 + w * 1.5 if w <= PLATEAU_PEAK_WEEK else 160.0
        add("e-incline", _day(w, 0), 3, 8, weight)

        # Barbell Row: genuinely progressing the whole way — must NOT be flagged.
        add("e-row", _day(w, 1), 3, 8, 135 + w * 1.0)
        add("e-row", _day(w, 3), 3, 10, 125 + w * 1.0)

        add("e-squat", _day(w, 5), 5, 5, 185 + w * 2.0)

        if w % 4 == 0:
            add("e-plank", _day(w, 2), 3, 15, 0.0)      # bodyweight
            add("e-mystery", _day(w, 2), 3, 12, 40.0)   # unclassified

    return {"units": "lb", "exercises": exercises, "lifts": lifts}


@pytest.fixture
def conn():
    return build_db(_payload())


# --------------------------------------------------------------------------
# The two headline statistics
# --------------------------------------------------------------------------

def test_push_frequency_is_exactly_one_per_week(conn):
    """The claim 'you're only logging push movements 1x/week' must be exact."""
    result = movement_type_frequency(conn, start=_day(0), end=_day(WEEKS))

    assert result["weeks"] == 52.0
    assert result["session_days"]["push"] == 52
    assert result["per_week"]["push"] == 1.0
    assert result["per_week"]["pull"] == 2.0
    assert result["per_week"]["legs"] == 1.0
    assert result["per_week"]["core"] == 0.25


def test_detects_the_planted_plateau_exactly(conn):
    plateaus = detect_plateaus(conn, min_weeks=8, min_sessions=4)
    by_name = {p["exercise"]: p for p in plateaus}

    assert "Incline Bench Press" in by_name
    incline = by_name["Incline Bench Press"]
    assert incline["best_day"] == _day(PLATEAU_PEAK_WEEK)
    assert incline["weeks_stalled"] == EXPECTED_STALLED_WEEKS
    assert incline["sessions_since"] == EXPECTED_SESSIONS_SINCE
    assert incline["movement_type"] == "push"
    # Epley on the planted peak: 165 * (1 + 8/30)
    assert incline["best_e1rm"] == pytest.approx(209.0, abs=0.1)


def test_progressing_exercise_is_not_flagged_as_plateaued(conn):
    """Barbell Row improves every week; flagging it would destroy trust."""
    names = {p["exercise"] for p in detect_plateaus(conn)}
    assert "Barbell Row" not in names
    assert "Back Squat" not in names


def test_bodyweight_exercise_is_never_a_plateau(conn):
    """An unchanging NULL e1RM is not a plateau — bodyweight progress is reps."""
    names = {p["exercise"] for p in detect_plateaus(conn, min_weeks=1, min_sessions=1)}
    assert "Hanging Leg Raise" not in names


# --------------------------------------------------------------------------
# The data-quality trap
# --------------------------------------------------------------------------

def test_unknown_movement_type_is_reported_not_hidden(conn):
    cov = overview(conn)["movement_type_coverage"]

    assert cov["unknown_set_groups"] == 13          # every 4th week over 52
    assert "Cable Thing" in cov["unclassified_exercises"]
    assert 0.0 < cov["classified_fraction"] < 1.0


def test_unknown_is_excluded_from_per_type_frequency(conn):
    """Unclassified work must not masquerade as a fifth movement type."""
    result = movement_type_frequency(conn, start=_day(0), end=_day(WEEKS))

    assert set(result["per_week"]) == {"push", "pull", "legs", "core"}
    assert result["unknown_sessions"] == 13


def test_null_and_garbage_movement_types_both_normalize_to_unknown():
    payload = {
        "units": "lb",
        "exercises": [
            {"id": "a", "name": "A", "movementType": None},
            {"id": "b", "name": "B", "movementType": "  PUSH "},
            {"id": "c", "name": "C", "movementType": "shoulders"},
        ],
        "lifts": [
            {"id": "1", "exerciseId": "a", "day": "2025-01-06", "sets": 1, "reps": 5, "weight": 100},
            {"id": "2", "exerciseId": "b", "day": "2025-01-06", "sets": 1, "reps": 5, "weight": 100},
            {"id": "3", "exerciseId": "c", "day": "2025-01-06", "sets": 1, "reps": 5, "weight": 100},
        ],
    }
    conn = build_db(payload)
    types = {r[0] for r in query(conn, "SELECT DISTINCT movement_type FROM lift_rows")["rows"]}
    assert types == {"unknown", "push"}


# --------------------------------------------------------------------------
# exercise_progression
# --------------------------------------------------------------------------

def test_progression_tracks_the_peak_and_the_stall(conn):
    result = exercise_progression(conn, "Incline Bench Press", granularity="month")

    assert result["found"] is True
    assert len(result["periods"]) == 12
    peaks = [p["best_e1rm"] for p in result["periods"]]
    assert max(peaks) == pytest.approx(209.0, abs=0.1)
    # Ends below its peak — that stall is the story the report needs to tell.
    assert result["latest_e1rm"] < max(peaks)


def test_progression_reports_a_verifiable_set_not_just_a_derived_number(conn):
    result = exercise_progression(conn, "Incline Bench Press")
    assert all("x" in p["best_set"] for p in result["periods"])


def test_progression_matches_exercise_name_case_insensitively(conn):
    assert exercise_progression(conn, "incline BENCH press")["found"] is True


def test_progression_reports_not_found_rather_than_raising(conn):
    result = exercise_progression(conn, "Zercher Squat")
    assert result["found"] is False
    assert result["periods"] == []


def test_progression_rejects_bad_granularity(conn):
    with pytest.raises(ToolError):
        exercise_progression(conn, "Back Squat", granularity="fortnight")


# --------------------------------------------------------------------------
# query guardrails
# --------------------------------------------------------------------------

@pytest.mark.parametrize("sql", [
    "DROP TABLE lifts",
    "DELETE FROM lifts",
    "INSERT INTO lifts VALUES ('x','e-row','2025-01-06',NULL,1,1,1,NULL)",
    "UPDATE lifts SET weight = 999",
    "ATTACH DATABASE '/tmp/evil.db' AS evil",
    "PRAGMA query_only = OFF",
    "CREATE TABLE hack (x INT)",
    "SELECT 1; DROP TABLE lifts",
    "",
    "   ",
])
def test_query_rejects_non_select(conn, sql):
    with pytest.raises(ToolError):
        query(conn, sql)


def test_query_allows_select_and_with(conn):
    assert query(conn, "SELECT COUNT(*) FROM lifts")["rows"][0][0] > 0
    cte = "WITH x AS (SELECT movement_type FROM lift_rows) SELECT COUNT(*) FROM x"
    assert query(conn, cte)["rows"][0][0] > 0


def test_query_tolerates_a_trailing_semicolon(conn):
    assert query(conn, "SELECT 1;")["rows"] == [[1]]


def test_query_truncates_large_result_sets(conn):
    result = query(conn, "SELECT * FROM lift_rows")
    assert result["truncated"] is True
    assert result["row_count"] <= 200


def test_query_surfaces_sql_errors_as_tool_errors(conn):
    with pytest.raises(ToolError):
        query(conn, "SELECT nope FROM lifts")


def test_database_is_physically_read_only(conn):
    """Even bypassing the prefix checks, the connection cannot mutate."""
    import sqlite3
    with pytest.raises(sqlite3.OperationalError):
        conn.execute("DELETE FROM lifts")


def test_tools_work_from_a_different_thread(conn):
    """Regression: the agent loop dispatches sync tools onto worker threads.

    SQLite connections are thread-bound by default, so without
    `check_same_thread=False` the very first tool call fails at runtime — in the
    deployed worker, after the user has already paid for the job.
    """
    import threading

    captured: dict = {}

    def call_from_worker():
        try:
            captured["rows"] = query(conn, "SELECT COUNT(*) FROM lifts")["rows"]
            captured["plateaus"] = len(detect_plateaus(conn))
        except Exception as exc:  # noqa: BLE001 — the assertion below reports it
            captured["error"] = exc

    t = threading.Thread(target=call_from_worker)
    t.start()
    t.join()

    assert "error" not in captured, f"tool failed off-thread: {captured.get('error')}"
    assert captured["rows"][0][0] > 0


# --------------------------------------------------------------------------
# overview + payload handling
# --------------------------------------------------------------------------

def test_overview_reports_the_planted_shape(conn):
    o = overview(conn)

    assert o["first_day"] == _day(0)
    # Last session is the week-51 Saturday: 51*7 + 5 == 362 days == 51.7 weeks.
    assert o["last_day"] == _day(WEEKS - 1, 5)
    assert o["weeks"] == pytest.approx(51.7, abs=0.05)
    # push 52 + pull 104 + legs 52 + core/mystery days overlap on Wednesdays
    assert o["sessions"] > 200
    assert any(e["exercise"] == "Barbell Row" for e in o["top_exercises"])
    assert o["frequency_per_week"]["lifetime"]["push"] == pytest.approx(1.02, abs=0.05)


def test_overview_on_empty_history_is_not_an_error():
    conn = build_db({"units": "lb", "exercises": [], "lifts": []})
    assert overview(conn)["empty"] is True


def test_orphan_lifts_are_dropped_not_fatal():
    payload = {
        "units": "lb",
        "exercises": [{"id": "a", "name": "A", "movementType": "push"}],
        "lifts": [
            {"id": "1", "exerciseId": "a", "day": "2025-01-06", "sets": 1, "reps": 5, "weight": 100},
            {"id": "2", "exerciseId": "ghost", "day": "2025-01-06", "sets": 1, "reps": 5, "weight": 100},
        ],
    }
    conn = build_db(payload)
    assert query(conn, "SELECT COUNT(*) FROM lifts")["rows"][0][0] == 1


def test_zero_set_or_zero_rep_rows_are_dropped():
    payload = {
        "units": "lb",
        "exercises": [{"id": "a", "name": "A", "movementType": "push"}],
        "lifts": [
            {"id": "1", "exerciseId": "a", "day": "2025-01-06", "sets": 0, "reps": 5, "weight": 100},
            {"id": "2", "exerciseId": "a", "day": "2025-01-06", "sets": 3, "reps": 0, "weight": 100},
            {"id": "3", "exerciseId": "a", "day": "2025-01-06", "sets": 3, "reps": 5, "weight": 100},
        ],
    }
    assert query(build_db(payload), "SELECT COUNT(*) FROM lifts")["rows"][0][0] == 1


def test_volume_uses_set_groups_not_bare_reps():
    """3x10@100 is 3000 of volume, not 1000 — set-group semantics."""
    payload = {
        "units": "lb",
        "exercises": [{"id": "a", "name": "A", "movementType": "push"}],
        "lifts": [{"id": "1", "exerciseId": "a", "day": "2025-01-06",
                   "sets": 3, "reps": 10, "weight": 100}],
    }
    conn = build_db(payload)
    assert query(conn, "SELECT volume, total_reps FROM lift_rows")["rows"][0] == [3000.0, 30]


@pytest.mark.parametrize("bad", [
    {"exercises": [], "lifts": "not-a-list"},
    {"exercises": "not-a-list", "lifts": []},
    {"exercises": [{"id": "", "name": "A"}], "lifts": []},
    {"exercises": [{"id": "a", "name": ""}], "lifts": []},
])
def test_malformed_payloads_raise_payload_error(bad):
    with pytest.raises(PayloadError):
        build_db(bad)


def test_malformed_day_is_rejected():
    payload = {
        "units": "lb",
        "exercises": [{"id": "a", "name": "A", "movementType": "push"}],
        "lifts": [{"id": "1", "exerciseId": "a", "day": "06/01/2025",
                   "sets": 1, "reps": 5, "weight": 100}],
    }
    with pytest.raises(PayloadError):
        build_db(payload)


def test_tools_survive_parallel_calls_on_one_connection(conn):
    """Regression: the model issues tool calls in parallel.

    A real run showed four `exercise_progression` calls dispatched in the same
    turn, each on its own worker thread against this one shared connection.
    `check_same_thread=False` lets those threads in but does not make concurrent
    use safe — `sqlite3.Connection` carries per-connection state, and `query()`
    sets a progress handler on it. Overlapping calls corrupted that state,
    surfacing as "SQL error: not an error" and then
    "SystemError: <Connection> returned NULL without setting an exception",
    and at other times simply deadlocking.

    Before the fix this hung well past two minutes; it now finishes in about a
    second, so the timeout is generous rather than tight.
    """
    import threading

    errors: list[str] = []
    completed: list[int] = []

    def hammer(i: int) -> None:
        try:
            for _ in range(20):
                query(conn, "SELECT movement_type, COUNT(*) FROM lift_rows GROUP BY movement_type")
                exercise_progression(conn, "Incline Bench Press", "quarter")
                movement_type_frequency(conn)
                detect_plateaus(conn)
            completed.append(i)
        except BaseException as exc:  # noqa: BLE001 — reported by the assertion below
            errors.append(f"{type(exc).__name__}: {exc}")

    threads = [threading.Thread(target=hammer, args=(i,), daemon=True) for i in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=60)

    assert not errors, f"concurrent tool calls raised: {errors[:3]}"
    assert len(completed) == 8, "a thread deadlocked or died silently"


def test_overview_composes_locked_tools_without_deadlocking(conn):
    """`overview` calls other tools that take the same lock, so it must be reentrant.

    A plain Lock here would deadlock the seed digest — which runs on every
    single analysis, before the model is even involved.
    """
    assert overview(conn)["set_groups"] > 0


def test_lift_rows_exposes_the_exercise_name_under_both_names(conn):
    """Regression: a real run wasted a turn on `SELECT name FROM lift_rows`.

    `exercises` calls the column `name`, so a model told that `lift_rows` is
    "the join" reasonably writes `name`. It only existed as `exercise`, so the
    query failed with "no such column: name" and burned a retry. Both work now.
    """
    by_alias = query(conn, "SELECT exercise FROM lift_rows LIMIT 1")["rows"][0][0]
    by_name = query(conn, "SELECT name FROM lift_rows LIMIT 1")["rows"][0][0]
    assert by_alias == by_name


def test_lift_rows_exposes_exercise_id_for_joining_back(conn):
    assert query(conn, "SELECT exercise_id FROM lift_rows LIMIT 1")["row_count"] == 1


def test_prompt_documents_every_lift_rows_column(conn):
    """The prompt is the only schema the model sees; drift here costs real turns.

    A column the model is never told about is one it either never uses or
    guesses at wrongly, and a wrong guess is a wasted round trip on a paid run.
    """
    import history_analysis_prompt as prompt_module

    cursor = conn.execute("SELECT * FROM lift_rows LIMIT 1")
    columns = [description[0] for description in cursor.description]

    undocumented = [c for c in columns if c not in prompt_module._SYSTEM_PROMPT]
    assert not undocumented, f"columns the model is never told about: {undocumented}"
