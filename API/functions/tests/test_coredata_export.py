"""Tests for the Core Data -> payload converter.

The fixture here builds a database in Core Data's own schema shape. That is a
fixture for the *converter's* correctness — a different thing from mocking a
training history to judge the report, which stays real-data-only. This script
gets run against a real store roughly once, so a silent conversion bug would
poison every conclusion drawn from it; hence exact assertions.
"""
import sqlite3
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from devtools.coredata_export import (
    CORE_DATA_EPOCH,
    KG_TO_LB,
    ExportError,
    export,
    find_store,
    to_datetime,
    to_display_weight,
    to_uuid,
)

# 2025-06-15 18:30 UTC expressed as a Core Data reference date.
KNOWN_MOMENT = datetime(2025, 6, 15, 18, 30, tzinfo=timezone.utc)
KNOWN_REFERENCE_SECONDS = (KNOWN_MOMENT - CORE_DATA_EPOCH).total_seconds()

BENCH_UUID = uuid.uuid4()


def _build_store(tmp_path: Path, *, with_movement_type: bool = True) -> Path:
    """A minimal database shaped the way Core Data generates one."""
    path = tmp_path / "Overload.sqlite"
    conn = sqlite3.connect(path)
    movement_col = ", ZMOVEMENTTYPE VARCHAR" if with_movement_type else ""
    conn.executescript(f"""
        CREATE TABLE ZEXERCISE (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
            ZRELEVANCE INTEGER, ZID BLOB, ZNAME VARCHAR, ZTIMESTAMP TIMESTAMP{movement_col}
        );
        CREATE TABLE ZLIFT (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
            ZREPS INTEGER, ZSETS INTEGER, ZEXERCISE INTEGER,
            ZWEIGHT FLOAT, ZID BLOB, ZTIMESTAMP TIMESTAMP, ZNOTES VARCHAR
        );
    """)

    if with_movement_type:
        conn.executemany(
            "INSERT INTO ZEXERCISE (Z_PK, ZID, ZNAME, ZMOVEMENTTYPE) VALUES (?, ?, ?, ?)",
            [
                (1, BENCH_UUID.bytes, "Incline Bench Press", "push"),
                (2, uuid.uuid4().bytes, "Barbell Row", "pull"),
                (3, uuid.uuid4().bytes, "Never Performed", "legs"),  # seeded, unused
            ],
        )
    else:
        conn.executemany(
            "INSERT INTO ZEXERCISE (Z_PK, ZID, ZNAME) VALUES (?, ?, ?)",
            [(1, BENCH_UUID.bytes, "Incline Bench Press")],
        )

    # 100 kg == 220.46 lb. Chosen so the conversion is unmistakable.
    conn.executemany(
        "INSERT INTO ZLIFT (Z_PK, ZID, ZEXERCISE, ZSETS, ZREPS, ZWEIGHT, ZTIMESTAMP, ZNOTES)"
        " VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        [
            (10, uuid.uuid4().bytes, 1, 3, 8, 100.0, KNOWN_REFERENCE_SECONDS, "felt good"),
            (11, uuid.uuid4().bytes, 2, 4, 10, 60.0, KNOWN_REFERENCE_SECONDS + 86400, None),
        ],
    )
    conn.commit()
    conn.close()
    return path


@pytest.fixture
def store(tmp_path):
    return _build_store(tmp_path)


# --------------------------------------------------------------------------
# The four conversions that would silently corrupt a real export
# --------------------------------------------------------------------------

def test_reference_date_is_not_unix_epoch():
    """Core Data counts from 2001-01-01Z. Treating it as Unix is 31 years out."""
    assert to_datetime(KNOWN_REFERENCE_SECONDS) == KNOWN_MOMENT
    assert to_datetime(0) == datetime(2001, 1, 1, tzinfo=timezone.utc)


def test_stored_kilograms_convert_to_display_pounds():
    """The store is always kg; an imperial user's 100 kg row displays as 220.46 lb."""
    assert to_display_weight(100.0, "lb") == pytest.approx(100 * KG_TO_LB, abs=0.01)
    assert to_display_weight(100.0, "kg") == 100.0
    assert to_display_weight(None, "lb") == 0.0


def test_blob_uuids_are_decoded():
    assert to_uuid(BENCH_UUID.bytes, 1) == str(BENCH_UUID)


def test_uuid_falls_back_to_primary_key_when_absent():
    assert to_uuid(None, 42) == "pk-42"


def test_export_applies_the_conversions_end_to_end(store):
    payload = export(store, units="lb", tz="UTC")

    bench = next(l for l in payload["lifts"] if l["exerciseId"] == "ex-1")
    assert bench["weight"] == pytest.approx(220.46, abs=0.01)
    assert bench["day"] == "2025-06-15"
    assert bench["ts"].startswith("2025-06-15T18:30")
    assert bench["sets"] == 3 and bench["reps"] == 8
    assert bench["notes"] == "felt good"


def test_metric_export_leaves_weights_alone(store):
    payload = export(store, units="kg", tz="UTC")
    bench = next(l for l in payload["lifts"] if l["exerciseId"] == "ex-1")
    assert bench["weight"] == 100.0


# --------------------------------------------------------------------------
# Payload shape
# --------------------------------------------------------------------------

def test_unused_exercises_are_excluded(store):
    """The app seeds 795 exercises; a catalogue is not training history."""
    payload = export(store, tz="UTC")
    names = {e["name"] for e in payload["exercises"]}
    assert names == {"Incline Bench Press", "Barbell Row"}
    assert "Never Performed" not in names


def test_lifts_are_sorted_chronologically(store):
    payload = export(store, tz="UTC")
    days = [l["day"] for l in payload["lifts"]]
    assert days == sorted(days)


def test_day_bucketing_follows_the_requested_timezone(tmp_path):
    """A late-evening lift lands on different days depending on the zone.

    02:00 UTC on the 16th is 19:00 the previous evening in Los Angeles. Day
    bucketing drives every frequency figure in the report, so which side of
    midnight a session falls on is not cosmetic.
    """
    path = tmp_path / "Overload.sqlite"
    conn = sqlite3.connect(path)
    conn.executescript("""
        CREATE TABLE ZEXERCISE (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZNAME VARCHAR,
                                ZMOVEMENTTYPE VARCHAR);
        CREATE TABLE ZLIFT (Z_PK INTEGER PRIMARY KEY, ZID BLOB, ZEXERCISE INTEGER,
                            ZSETS INTEGER, ZREPS INTEGER, ZWEIGHT FLOAT,
                            ZTIMESTAMP TIMESTAMP, ZNOTES VARCHAR);
    """)
    conn.execute("INSERT INTO ZEXERCISE VALUES (1, ?, 'Back Squat', 'legs')", (uuid.uuid4().bytes,))
    evening = datetime(2025, 6, 16, 2, 0, tzinfo=timezone.utc)
    conn.execute(
        "INSERT INTO ZLIFT VALUES (1, ?, 1, 5, 5, 100.0, ?, NULL)",
        (uuid.uuid4().bytes, (evening - CORE_DATA_EPOCH).total_seconds()),
    )
    conn.commit()
    conn.close()

    assert export(path, tz="UTC")["lifts"][0]["day"] == "2025-06-16"
    assert export(path, tz="America/Los_Angeles")["lifts"][0]["day"] == "2025-06-15"


def test_timezone_choice_is_recorded_in_the_payload(store):
    """So a later export is comparable rather than silently bucketed differently."""
    assert export(store, tz="UTC")["timezone"] == "UTC"
    assert export(store, tz="America/Los_Angeles")["timezone"] == "America/Los_Angeles"


def test_output_feeds_build_db_directly(store):
    """The converter's contract is history_db's input contract."""
    from history_analysis_tools import overview
    from history_db import build_db

    payload = export(store, tz="UTC")
    digest = overview(build_db(payload))
    assert digest["set_groups"] == 2
    assert digest["movement_type_coverage"]["classified_fraction"] == 1.0


def test_missing_movement_type_column_is_tolerated(tmp_path):
    """Older stores predate the attribute; it should degrade, not crash."""
    payload = export(_build_store(tmp_path, with_movement_type=False), tz="UTC")
    assert all(e["movementType"] is None for e in payload["exercises"])


# --------------------------------------------------------------------------
# Failure messages — this runs against real data once, so failures must explain
# --------------------------------------------------------------------------

def test_missing_table_names_what_it_found(tmp_path):
    path = tmp_path / "Overload.sqlite"
    sqlite3.connect(path).executescript("CREATE TABLE ZSOMETHINGELSE (Z_PK INTEGER);")
    with pytest.raises(ExportError, match="ZEXERCISE"):
        export(path)


def test_missing_column_names_the_column(tmp_path):
    path = tmp_path / "Overload.sqlite"
    conn = sqlite3.connect(path)
    conn.executescript("""
        CREATE TABLE ZEXERCISE (Z_PK INTEGER PRIMARY KEY, ZNAME VARCHAR);
        CREATE TABLE ZLIFT (Z_PK INTEGER PRIMARY KEY, ZEXERCISE INTEGER);
    """)
    conn.commit()
    conn.close()
    with pytest.raises(ExportError, match="ZTIMESTAMP"):
        export(path)


def test_rejects_unknown_units(store):
    with pytest.raises(ExportError, match="units"):
        export(store, units="stone")


def test_find_store_locates_the_file_inside_a_container(tmp_path):
    """Mirrors an Xcode container download's directory layout."""
    nested = tmp_path / "Heavier.xcappdata" / "AppData" / "Library" / "Application Support"
    nested.mkdir(parents=True)
    _build_store(nested)
    assert find_store(tmp_path / "Heavier.xcappdata").name == "Overload.sqlite"


def test_find_store_reports_a_missing_path(tmp_path):
    with pytest.raises(ExportError, match="No such path"):
        find_store(tmp_path / "nope")


def test_wal_contents_are_included(tmp_path):
    """Recent lifts can sit unmerged in -wal; missing them would lose newest data."""
    path = _build_store(tmp_path)
    conn = sqlite3.connect(path)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute(
        "INSERT INTO ZLIFT (Z_PK, ZID, ZEXERCISE, ZSETS, ZREPS, ZWEIGHT, ZTIMESTAMP)"
        " VALUES (99, ?, 1, 5, 5, 80.0, ?)",
        (uuid.uuid4().bytes, KNOWN_REFERENCE_SECONDS + 172800),
    )
    conn.commit()  # stays in the WAL, not checkpointed into the main file
    conn.close()

    payload = export(path, tz="UTC")
    assert len(payload["lifts"]) == 3, "a lift left in the WAL was dropped"
