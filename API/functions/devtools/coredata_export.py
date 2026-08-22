"""Convert Heavier's Core Data store into a history-analysis payload.

Developer tool, not deployed. It exists because the iOS export does not yet
exist, and the analysis cannot be judged on synthetic data — only a real
history shows whether the report is any good.

Getting the store:

    Xcode -> Window -> Devices & Simulators -> your device -> Heavier
    -> gear menu -> Download Container...

That produces a `.xcappdata` bundle; point this script at the bundle and it
finds `Overload.sqlite` inside. A direct path to the .sqlite also works.

Run it by path, from anywhere:

    python API/functions/devtools/coredata_export.py \
        ~/Downloads/Heavier.xcappdata -o history.json

The `-m devtools.coredata_export` form also works, but only with the working
directory set to `API/functions` — Python resolves `-m` against the path before
any of this file runs, so from elsewhere it fails with a bare
"No module named 'devtools'" that points at the wrong problem.

Four things about Core Data's schema are easy to get wrong, and each would
silently corrupt every conclusion drawn from the export, so each is handled
explicitly below: reference-date timestamps, kilogram storage, BLOB UUIDs, and
data sitting unmerged in the write-ahead log.
"""
from __future__ import annotations

import argparse
import json
import shutil
import sqlite3
import sys
import tempfile
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

# Core Data stores dates as seconds since 2001-01-01T00:00:00Z, not the Unix
# epoch. Misreading one for the other puts every lift 31 years out.
CORE_DATA_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)

# `Lift+Weight.swift` normalizes on write and localizes on read, so weights in
# the store are always kilograms regardless of the user's display setting.
# Matches Constants.Measurement.Conversion.MetricImperialConversion.factor.
KG_TO_LB = 2.20462

STORE_FILENAME = "Overload.sqlite"


class ExportError(RuntimeError):
    """Something about the store isn't what we expect. Always explain what."""


# --------------------------------------------------------------------------
# Locating and opening the store
# --------------------------------------------------------------------------

def find_store(path: Path) -> Path:
    """Accept a .xcappdata bundle, a containing directory, or the file itself."""
    if path.is_file():
        return path
    if not path.exists():
        raise ExportError(f"No such path: {path}")

    exact = [p for p in path.rglob(STORE_FILENAME)]
    if exact:
        return exact[0]

    # Fall back to any .sqlite, but only when there's exactly one — guessing
    # between several would be worse than asking.
    candidates = [p for p in path.rglob("*.sqlite")]
    if len(candidates) == 1:
        return candidates[0]
    if not candidates:
        raise ExportError(
            f"No {STORE_FILENAME} found under {path}. If you downloaded a container, "
            "the store is usually at AppData/Library/Application Support/."
        )
    listing = "\n  ".join(str(c) for c in candidates)
    raise ExportError(f"Several .sqlite files under {path}; pass one directly:\n  {listing}")


def open_store(store: Path) -> tuple[sqlite3.Connection, tempfile.TemporaryDirectory]:
    """Copy the store (with its WAL sidecars) to temp, then open it.

    Recent lifts may still be sitting in `-wal`, unmerged into the main file.
    Opening the original read-only can miss them, and opening it read-write
    would mutate a file the user may still need. Copying all three and opening
    the copy gets a clean checkpoint without touching the original.
    """
    tmp = tempfile.TemporaryDirectory(prefix="heavier-export-")
    target = Path(tmp.name) / store.name
    shutil.copy2(store, target)
    for suffix in ("-wal", "-shm"):
        sidecar = store.with_name(store.name + suffix)
        if sidecar.exists():
            shutil.copy2(sidecar, target.with_name(target.name + suffix))

    conn = sqlite3.connect(target)
    conn.row_factory = sqlite3.Row
    return conn, tmp


def columns_of(conn: sqlite3.Connection, table: str) -> dict[str, str]:
    """Map UPPERCASE column name -> actual name, or raise if the table is absent."""
    rows = conn.execute(f"PRAGMA table_info({table})").fetchall()
    if not rows:
        raise ExportError(
            f"Table {table} not found. Is this really a Heavier store? "
            f"Tables present: {_table_names(conn)}"
        )
    return {r["name"].upper(): r["name"] for r in rows}


def _table_names(conn: sqlite3.Connection) -> str:
    rows = conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
    return ", ".join(r["name"] for r in rows) or "(none)"


def require(cols: dict[str, str], table: str, *names: str) -> list[str]:
    """Resolve expected column names, naming the missing one if absent.

    Core Data's generated schema is stable in practice but not contractual, so
    failing with "ZWEIGHT missing from ZLIFT" beats producing a wrong export.
    """
    resolved = []
    for name in names:
        if name not in cols:
            raise ExportError(
                f"Column {name} missing from {table}. Found: {', '.join(sorted(cols))}"
            )
        resolved.append(cols[name])
    return resolved


# --------------------------------------------------------------------------
# Value conversion
# --------------------------------------------------------------------------

def to_datetime(value: Any) -> datetime | None:
    """Core Data reference date (seconds since 2001-01-01Z) -> aware datetime."""
    if value is None:
        return None
    try:
        return CORE_DATA_EPOCH + timedelta(seconds=float(value))
    except (TypeError, ValueError):
        return None


def to_uuid(value: Any, fallback: Any) -> str:
    """UUID attributes are 16-byte BLOBs; tolerate text, fall back to Z_PK."""
    if isinstance(value, (bytes, bytearray)) and len(value) == 16:
        return str(uuid.UUID(bytes=bytes(value)))
    if isinstance(value, str) and value:
        return value
    return f"pk-{fallback}"


def to_display_weight(kg: Any, units: str) -> float:
    """Stored kilograms -> the user's display units."""
    try:
        value = float(kg or 0.0)
    except (TypeError, ValueError):
        return 0.0
    return round(value * KG_TO_LB, 2) if units == "lb" else round(value, 2)


# --------------------------------------------------------------------------
# Export
# --------------------------------------------------------------------------

def export(
    store: Path,
    units: str = "lb",
    tz: str | None = None,
) -> dict[str, Any]:
    """Read the store and produce the payload `history_db.build_db` consumes."""
    if units not in ("lb", "kg"):
        raise ExportError("units must be 'lb' or 'kg'")
    zone = ZoneInfo(tz) if tz else datetime.now().astimezone().tzinfo

    conn, tmp = open_store(store)
    try:
        ex_cols = columns_of(conn, "ZEXERCISE")
        lift_cols = columns_of(conn, "ZLIFT")

        ex_pk, ex_name = require(ex_cols, "ZEXERCISE", "Z_PK", "ZNAME")
        # movementType is optional in the model and absent in older stores.
        ex_movement = ex_cols.get("ZMOVEMENTTYPE")
        ex_id = ex_cols.get("ZID")

        l_pk, l_ex, l_ts, l_sets, l_reps = require(
            lift_cols, "ZLIFT", "Z_PK", "ZEXERCISE", "ZTIMESTAMP", "ZSETS", "ZREPS"
        )
        l_weight = lift_cols.get("ZWEIGHT")
        l_notes = lift_cols.get("ZNOTES")
        l_id = lift_cols.get("ZID")

        lift_rows = conn.execute(f"SELECT * FROM ZLIFT WHERE {l_ex} IS NOT NULL").fetchall()

        lifts: list[dict[str, Any]] = []
        used_exercise_pks: set[Any] = set()
        skipped_no_timestamp = 0

        for row in lift_rows:
            moment = to_datetime(row[l_ts])
            if moment is None:
                skipped_no_timestamp += 1
                continue
            local = moment.astimezone(zone)
            used_exercise_pks.add(row[l_ex])
            lifts.append({
                "id": to_uuid(row[l_id] if l_id else None, row[l_pk]),
                "exerciseId": f"ex-{row[l_ex]}",
                # Local-time day, matching the app's own bucketing decision.
                "day": local.date().isoformat(),
                "ts": moment.isoformat(),
                "sets": int(row[l_sets] or 0),
                "reps": int(row[l_reps] or 0),
                "weight": to_display_weight(row[l_weight] if l_weight else 0.0, units),
                "notes": row[l_notes] if l_notes else None,
            })

        # Only exercises the user has actually lifted. The app seeds 795 default
        # exercises; exporting all of them would bloat the payload and present a
        # catalogue as though it were training history.
        exercises = []
        for row in conn.execute("SELECT * FROM ZEXERCISE").fetchall():
            if row[ex_pk] not in used_exercise_pks:
                continue
            exercises.append({
                "id": f"ex-{row[ex_pk]}",
                "name": row[ex_name] or "",
                "movementType": row[ex_movement] if ex_movement else None,
            })

        lifts.sort(key=lambda l: l["ts"])
        payload = {
            "units": units,
            "timezone": str(zone),
            "exportedAt": datetime.now(timezone.utc).isoformat(),
            "exercises": exercises,
            "lifts": lifts,
        }
        if skipped_no_timestamp:
            payload["skippedLiftsWithoutTimestamp"] = skipped_no_timestamp
        return payload
    finally:
        conn.close()
        tmp.cleanup()


def summarize(payload: dict[str, Any]) -> str:
    lifts = payload["lifts"]
    if not lifts:
        return "No lifts found."
    days = {l["day"] for l in lifts}
    classified = sum(
        1 for l in lifts
        if next((e for e in payload["exercises"] if e["id"] == l["exerciseId"]), {}).get("movementType")
    )
    return (
        f"{len(lifts):,} set-groups across {len(days):,} training days\n"
        f"{len(payload['exercises']):,} exercises used\n"
        f"{lifts[0]['day']} -> {lifts[-1]['day']}\n"
        f"movement type known for {classified / len(lifts):.0%} of set-groups\n"
        f"units: {payload['units']}   timezone: {payload['timezone']}"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Convert a Heavier Core Data store into a history-analysis payload.",
    )
    parser.add_argument("store", type=Path,
                        help="Path to a .xcappdata container, a directory, or Overload.sqlite")
    parser.add_argument("-o", "--output", type=Path, default=Path("history.json"))
    parser.add_argument("--units", choices=("lb", "kg"), default="lb",
                        help="Display units. The store is always kg; lb converts. (default: lb)")
    parser.add_argument("--timezone", default=None,
                        help="IANA zone for day bucketing (default: this machine's local zone)")
    args = parser.parse_args(argv)

    try:
        store = find_store(args.store)
        payload = export(store, units=args.units, tz=args.timezone)
    except ExportError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    args.output.write_text(json.dumps(payload, ensure_ascii=False, indent=2))
    print(f"read  {store}")
    print(f"wrote {args.output}\n")
    print(summarize(payload))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
