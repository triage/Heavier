"""Apply merged Siri correction batches to Firestore.

Usage:
    python apply.py API/siri_corrections/batches/2026-11-22.json [...]

Every file is validated before anything is written; if any is malformed, the
run exits 1 and writes nothing. Run by `.github/workflows/siri-corrections-apply.yml`
on merge, and safe to re-run.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any

from apply_core import BatchError, FirestorePairs, PairStore, apply_batch, validate_batch


def _store() -> PairStore:
    from firebase_setup import firestore_client

    return FirestorePairs(firestore_client())


def main(argv: list[str] | None = None) -> int:
    paths = [Path(p) for p in (sys.argv[1:] if argv is None else argv)]
    if not paths:
        print("usage: apply.py BATCH.json [...]", file=sys.stderr)
        return 2

    batches: list[tuple[str, Any]] = []
    for path in paths:
        try:
            batch = json.loads(path.read_text(encoding="utf-8"))
            validate_batch(batch)
        except (OSError, json.JSONDecodeError, BatchError) as e:
            print(f"{path}: {e}", file=sys.stderr)
            return 1
        batches.append((path.stem, batch))

    store = _store()
    for name, batch in batches:
        written = apply_batch(store, batch, name)
        print(f"{name}: {written} pairs updated")
    return 0


if __name__ == "__main__":
    sys.exit(main())
