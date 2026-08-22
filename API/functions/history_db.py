"""In-memory SQLite over a user's full lift history.

The whole point of this module is that the model never sees raw lift rows. The
client uploads its entire history once; we load it here and the analysis tools
(`history_analysis_tools.py`) query it. Only tool *results* — a few hundred
tokens each — ever enter the model's context window, which is what decouples
cost and accuracy from how long the user has been training.

Two semantics that are easy to get wrong and are asserted throughout:

1. **One `lifts` row is a set-group, not a set.** `3 x 10 @ 135` is a single row
   with `sets=3, reps=10, weight=135`. Volume is therefore `sets * reps * weight`,
   never `reps * weight`.
2. **`weight = 0` means bodyweight**, not "no load" (see `Lift+Bodyweight.swift`).
   Tonnage-based metrics silently erase bodyweight work, which matters most for
   core, so callers must use rep/set counts there rather than volume.

The connection is switched to `query_only` after loading, so every tool —
including the free-form `query()` — is physically incapable of mutating it.
"""
from __future__ import annotations

import sqlite3
import threading
from contextlib import contextmanager
from typing import Any, Iterator

# Guard against a malformed or hostile payload. A decade of dense training is
# well under this; see the sizing table in docs/history-analysis-feasibility.md.
MAX_LIFT_ROWS = 100_000
MAX_EXERCISE_ROWS = 5_000

MOVEMENT_TYPES = ("push", "pull", "legs", "core")
UNKNOWN = "unknown"

SCHEMA = """
CREATE TABLE exercises (
    id            TEXT PRIMARY KEY,
    name          TEXT NOT NULL,
    movement_type TEXT NOT NULL
);
CREATE TABLE lifts (
    id          TEXT PRIMARY KEY,
    exercise_id TEXT NOT NULL REFERENCES exercises(id),
    day         TEXT NOT NULL,   -- 'YYYY-MM-DD', local-time day, bucketed client-side
    ts          TEXT,            -- ISO8601
    sets        INTEGER NOT NULL,
    reps        INTEGER NOT NULL,
    weight      REAL NOT NULL,   -- user's display units; 0 == bodyweight
    notes       TEXT
);
CREATE INDEX idx_lifts_day ON lifts(day);
CREATE INDEX idx_lifts_ex_day ON lifts(exercise_id, day);
CREATE VIEW lift_rows AS
    SELECT l.id, l.exercise_id, l.day, l.ts, l.sets, l.reps, l.weight, l.notes,
           -- Exposed under both names on purpose. `exercises` calls it `name`,
           -- so a model told this view is "the join" reasonably writes
           -- `SELECT name FROM lift_rows`; that guess cost a wasted turn and a
           -- retry in a real run. An alias is cheaper than expecting the model
           -- to remember which side of the join renamed the column.
           e.name AS exercise, e.name AS name, e.movement_type,
           (l.sets * l.reps * l.weight) AS volume,
           (l.sets * l.reps)            AS total_reps
    FROM lifts l JOIN exercises e ON e.id = l.exercise_id;
"""


class PayloadError(ValueError):
    """The uploaded history is malformed. Surfaced to the client as a 400."""


class HistoryConnection(sqlite3.Connection):
    """A connection that carries its own lock.

    The model issues tool calls **in parallel** — four `exercise_progression`
    calls in the same turn is normal — and the agent runs each on its own
    worker thread against this one shared connection. `check_same_thread=False`
    lets those threads in, but it does not make concurrent use safe:
    `sqlite3.Connection` keeps per-connection state (notably the progress
    handler and the last error) that two threads will corrupt between them.
    In practice that surfaced as `SQL error: not an error` followed by
    `SystemError: <Connection> returned NULL without setting an exception`.

    Serializing on this lock costs nothing worth measuring — every query here
    runs against an in-memory database in well under a millisecond — and the
    model still gets to *request* calls in parallel, which is where the latency
    saving actually is.

    Reentrant because `overview()` composes other tools that take the same lock.
    """

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        self.lock = threading.RLock()


# Connections built anywhere other than `build_db` (a hand-rolled test fixture,
# say) have no lock of their own; one shared fallback keeps them correct at the
# cost of over-serializing, which beats racing.
_FALLBACK_LOCK = threading.RLock()


@contextmanager
def locked(conn: sqlite3.Connection) -> Iterator[None]:
    """Hold the connection's lock for the duration of a query.

    Every tool must use this. Anything touching connection-level state — and
    `query()` sets a progress handler, which is connection-level — is unsafe
    without it the moment two tool calls overlap.
    """
    with getattr(conn, "lock", _FALLBACK_LOCK):
        yield


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise PayloadError(message)


def _normalize_movement_type(raw: Any) -> str:
    """Collapse null/blank/unrecognized movement types to a single `unknown`.

    `Exercise.movementType` is optional in Core Data and is backfilled remotely
    for user-created exercises, so a real user can legitimately have holes here.
    Keeping them as one explicit bucket (rather than NULL) means coverage is
    measurable, and the tools can exclude it from denominators instead of
    silently treating it as a fifth movement type.
    """
    if not isinstance(raw, str):
        return UNKNOWN
    value = raw.strip().lower()
    return value if value in MOVEMENT_TYPES else UNKNOWN


def build_db(payload: dict) -> sqlite3.Connection:
    """Load an uploaded history payload into a read-only in-memory database.

    Expected shape:
        {
          "units": "lb",
          "exercises": [{"id", "name", "movementType"}],
          "lifts":     [{"id", "exerciseId", "day", "ts", "sets", "reps", "weight", "notes"}]
        }
    """
    _require(isinstance(payload, dict), "payload must be an object")

    exercises = payload.get("exercises")
    lifts = payload.get("lifts")
    _require(isinstance(exercises, list), "payload.exercises must be an array")
    _require(isinstance(lifts, list), "payload.lifts must be an array")
    _require(len(exercises) <= MAX_EXERCISE_ROWS, f"too many exercises (max {MAX_EXERCISE_ROWS})")
    _require(len(lifts) <= MAX_LIFT_ROWS, f"too many lifts (max {MAX_LIFT_ROWS})")

    # `check_same_thread=False` is required, not an optimization: the agent loop
    # runs async and dispatches sync tools onto worker threads, so the thread
    # that builds this database is not the thread that queries it. Python's
    # same-thread guard is the conservative default; `sqlite3.threadsafety == 3`
    # means the underlying library is compiled serialized and shares connections
    # safely. Combined with `query_only` below there are no writes to serialize
    # anyway. Without this, the first tool call fails at runtime.
    conn = sqlite3.connect(":memory:", check_same_thread=False, factory=HistoryConnection)
    conn.row_factory = sqlite3.Row
    conn.executescript(SCHEMA)

    seen: set[str] = set()
    exercise_rows = []
    for raw in exercises:
        _require(isinstance(raw, dict), "each exercise must be an object")
        ex_id, name = raw.get("id"), raw.get("name")
        _require(isinstance(ex_id, str) and ex_id != "", "exercise.id must be a non-empty string")
        _require(isinstance(name, str) and name != "", f"exercise.name missing for {ex_id}")
        if ex_id in seen:
            continue  # tolerate duplicate rows rather than failing a whole upload
        seen.add(ex_id)
        exercise_rows.append((ex_id, name, _normalize_movement_type(raw.get("movementType"))))

    conn.executemany("INSERT INTO exercises VALUES (?, ?, ?)", exercise_rows)

    lift_rows = []
    seen_lifts: set[str] = set()
    for raw in lifts:
        _require(isinstance(raw, dict), "each lift must be an object")
        lift_id, ex_id, day = raw.get("id"), raw.get("exerciseId"), raw.get("day")
        _require(isinstance(lift_id, str) and lift_id != "", "lift.id must be a non-empty string")
        if lift_id in seen_lifts:
            continue
        seen_lifts.add(lift_id)
        # Drop orphans rather than failing: a lift whose exercise didn't make it
        # into the export is unusable, but shouldn't sink an otherwise good upload.
        if ex_id not in seen:
            continue
        _require(
            isinstance(day, str) and len(day) == 10 and day[4] == "-" and day[7] == "-",
            f"lift.day must be 'YYYY-MM-DD' (got {day!r})",
        )
        try:
            sets_ = int(raw.get("sets") or 0)
            reps_ = int(raw.get("reps") or 0)
            weight_ = float(raw.get("weight") or 0.0)
        except (TypeError, ValueError):
            raise PayloadError(f"lift {lift_id} has non-numeric sets/reps/weight")
        # A zero-set or zero-rep row contributes nothing and would divide badly.
        if sets_ <= 0 or reps_ <= 0:
            continue
        notes = raw.get("notes")
        lift_rows.append(
            (lift_id, ex_id, day, raw.get("ts"), sets_, reps_, max(weight_, 0.0),
             notes if isinstance(notes, str) else None)
        )

    conn.executemany("INSERT INTO lifts VALUES (?, ?, ?, ?, ?, ?, ?, ?)", lift_rows)
    conn.commit()

    # From here the database is immutable. Every tool, including free-form SQL,
    # inherits this — it is the primary guardrail, not the SELECT-prefix check.
    conn.execute("PRAGMA query_only = ON")
    return conn
