"""Daily Siri correction review: export pending pairs, review them, write a batch for a PR.

Usage:
    python review.py [--dry-run] [--out-dir DIR] [--body-file PATH] [--config PATH]

Needs Firestore credentials (Application Default Credentials, e.g.
`gcloud auth application-default login`, or the workflow's service account)
and `ANTHROPIC_API_KEY`. `--dry-run` prints the batch and the PR text instead
of writing files. The workflow (`.github/workflows/siri-corrections-review.yml`)
turns a written batch into a pull request.
"""
from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

from review_core import Config, Pair, Verdict, batch_name, build_batch, load_config, merge_verdicts, pr_body, review_with_claude, select_pairs

HERE = Path(__file__).resolve().parent
DEFAULT_CONFIG = HERE / "config.json"
DEFAULT_OUT_DIR = HERE / "batches"


def load_pending_pairs(db: Any) -> list[Pair]:
    """Every pending pair, across all languages."""
    from google.cloud.firestore_v1.base_query import FieldFilter

    from siri_pool import COLLECTION, PAIRS, Status

    pairs: list[Pair] = []
    for language in db.collection(COLLECTION).stream():
        query = language.reference.collection(PAIRS).where(filter=FieldFilter("status", "==", Status.PENDING))
        for doc in query.stream():
            data = doc.to_dict()
            pairs.append(Pair(
                pairId=doc.id,
                lang=language.id,
                heard=data["heard"],
                exercise=data["exercise"],
                users=data.get("users", 0),
                confirmations=data.get("confirmations", 0),
                lastScore=data.get("lastScore"),
                firstSeen=data["firstSeen"],
            ))
    return pairs


def _vocabulary() -> list[str]:
    from vocabulary import vocabulary_get_exercises

    return vocabulary_get_exercises() or []


def run(
    *,
    db: Any,
    now: datetime,
    config: Config,
    out_dir: Path,
    body_path: Path,
    dry_run: bool,
    reviewer: Callable[[list[Pair], str], list[Verdict]] = review_with_claude,
    vocabulary_loader: Callable[[], list[str]] = _vocabulary,
    pairs_loader: Callable[[Any], list[Pair]] = load_pending_pairs,
) -> Path | None:
    """Write this run's batch and its PR text; return the batch path, or None if there's nothing to propose."""
    selected = select_pairs(pairs_loader(db), vocabulary_loader(), config)
    if not selected:
        print("No pending pairs to propose.")
        return None

    verdicts = merge_verdicts(selected, reviewer(selected, config.model))
    batch = build_batch(batch_name(now), config, selected, verdicts)
    batch_json = json.dumps(batch, ensure_ascii=False, indent=2) + "\n"
    body = pr_body(batch)

    if dry_run:
        print(batch_json)
        print(body)
        return None

    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{batch['batch']}.json"
    # "x" mode: an approved batch already on main is the record of what was approved; never replace it.
    with path.open("x", encoding="utf-8") as f:
        f.write(batch_json)
    body_path.write_text(body, encoding="utf-8")
    print(f"Wrote {path} ({len(batch['approve'])} approve, {len(batch['dropped'])} dropped).")
    return path


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dry-run", action="store_true", help="print the batch instead of writing it")
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    parser.add_argument("--body-file", type=Path, default=Path("pr_body.md"),
                        help="where to write the PR text (keep it out of the repo)")
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    args = parser.parse_args(argv)

    from firebase_setup import firestore_client

    run(
        db=firestore_client(),
        now=datetime.now(timezone.utc),
        config=load_config(args.config),
        out_dir=args.out_dir,
        body_path=args.body_file,
        dry_run=args.dry_run,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
