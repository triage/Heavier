#!/usr/bin/env python3
"""Diff two daily-goal reports — typically cloud vs on-device.

Both halves of the comparison write the same report shape:

    {"source": ..., "model": ..., "corpus_version": ..., "generated_at": ...,
     "results": [{"id", "goal", "units", "weight", "reps", "sets", "change",
                  "reason", "violations", "error"}]}

Produce them with:

    # cloud, from API/functions
    ANTHROPIC_API_KEY=sk-... EXERCISE_GOAL_REPORT=/tmp/cloud.json \\
        pytest -m integration tests/test_exercise_goal_integration.py

    # on-device, from the repo root
    RUN_ONDEVICE_INTEGRATION=1 EXERCISE_GOAL_REPORT=/tmp/on-device.json \\
        xcodebuild test -scheme Heavier \\
        -only-testing:HeavierTests/OnDeviceRecommendedLiftIntegrationTests

then:

    python scripts/compare_recommended_lift.py /tmp/cloud.json /tmp/on-device.json

Exit status is 0 when the reports could be compared, 1 when a report is
unreadable or the two cover different corpus versions. Disagreement between the
models is the thing you are here to read, not an error — use --max-weight-drift
if you want a threshold to fail on.
"""
from __future__ import annotations

import argparse
import json
import sys
from typing import Any, Optional

# Smallest plate a lifter can add, per unit. A weight difference at or below
# this is the two models landing on adjacent notches of the same answer.
INCREMENT = {"lb": 5.0, "kg": 2.5}


def load_report(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as handle:
            report = json.load(handle)
    except OSError as exc:
        sys.exit(f"Cannot read {path}: {exc}")
    except json.JSONDecodeError as exc:
        sys.exit(f"{path} is not valid JSON: {exc}")

    if "results" not in report:
        sys.exit(f"{path} has no 'results' — is it a comparison report?")
    return report


def index_results(report: dict) -> dict[str, dict]:
    return {row["id"]: row for row in report["results"]}


def fmt_number(value: Any) -> str:
    if value is None:
        return "-"
    if isinstance(value, float) and value == int(value):
        return str(int(value))
    return str(value)


def fmt_recommendation(row: Optional[dict]) -> str:
    if row is None:
        return "(absent)"
    if row.get("error"):
        return "ERROR"
    return (
        f"{fmt_number(row.get('sets'))}x{fmt_number(row.get('reps'))}"
        f" @ {fmt_number(row.get('weight'))}"
    )


def weight_drift(left: dict, right: dict) -> Optional[float]:
    lhs, rhs = left.get("weight"), right.get("weight")
    if lhs is None or rhs is None:
        return None
    return rhs - lhs


def compare(left_report: dict, right_report: dict, max_weight_drift: Optional[float]) -> int:
    left_rows = index_results(left_report)
    right_rows = index_results(right_report)

    left_name = left_report.get("source", "left")
    right_name = right_report.get("source", "right")

    if left_report.get("corpus_version") != right_report.get("corpus_version"):
        sys.exit(
            f"Corpus version mismatch: {left_name} ran v{left_report.get('corpus_version')}, "
            f"{right_name} ran v{right_report.get('corpus_version')}. Re-run both."
        )

    print(f"{left_name} ({left_report.get('model')}) vs {right_name} ({right_report.get('model')})")
    print(f"corpus v{left_report.get('corpus_version')}")
    print()

    header = f"{'scenario':<38} {left_name:>18} {right_name:>18}  {'Δ weight':>9}  flags"
    print(header)
    print("-" * len(header))

    only_left = sorted(set(left_rows) - set(right_rows))
    only_right = sorted(set(right_rows) - set(left_rows))
    shared = [row["id"] for row in left_report["results"] if row["id"] in right_rows]

    agreements = {"weight_within_one_increment": 0, "reps": 0, "sets": 0, "change": 0}
    left_violations = right_violations = 0
    comparable = 0
    drift_failures: list[str] = []

    for scenario_id in shared:
        left, right = left_rows[scenario_id], right_rows[scenario_id]
        units = left.get("units") or right.get("units") or "lb"
        increment = INCREMENT.get(units, 5.0)

        drift = weight_drift(left, right)
        flags: list[str] = []

        errored = [
            f"{name} errored: {row['error']}"
            for row, name in ((left, left_name), (right, right_name))
            if row.get("error")
        ]

        if errored:
            # One side has no numbers, so field-by-field comparison would just
            # be noise. Report the failure and move on.
            flags.extend(errored)
        else:
            comparable += 1

            if drift is not None and abs(drift) <= increment:
                agreements["weight_within_one_increment"] += 1
            elif drift is not None:
                flags.append(f"weight differs by {fmt_number(abs(drift))} {units}")

            if left.get("reps") == right.get("reps"):
                agreements["reps"] += 1
            else:
                flags.append("reps differ")

            if left.get("sets") == right.get("sets"):
                agreements["sets"] += 1
            else:
                flags.append("sets differ")

            if left.get("change") == right.get("change"):
                agreements["change"] += 1

            if max_weight_drift is not None and drift is not None and abs(drift) > max_weight_drift:
                drift_failures.append(
                    f"{scenario_id}: weight drifted {fmt_number(abs(drift))} {units}"
                )

        if left.get("violations"):
            left_violations += 1
            flags.append(f"{left_name}: {'; '.join(left.get('violations'))}")
        if right.get("violations"):
            right_violations += 1
            flags.append(f"{right_name}: {'; '.join(right.get('violations'))}")

        drift_cell = "-" if drift is None else f"{drift:+.4g}"
        print(
            f"{scenario_id:<38} {fmt_recommendation(left):>18} {fmt_recommendation(right):>18}"
            f"  {drift_cell:>9}  {'; '.join(flags)}"
        )

    print()
    total = len(shared)
    if not total:
        print("No scenarios in common.")
    else:
        summary = [
            ("weight within one increment", f"{agreements['weight_within_one_increment']}/{comparable}"),
            ("identical reps", f"{agreements['reps']}/{comparable}"),
            ("identical sets", f"{agreements['sets']}/{comparable}"),
            ("identical change label", f"{agreements['change']}/{comparable}"),
            (f"{left_name} out of bounds", f"{left_violations}/{total}"),
            (f"{right_name} out of bounds", f"{right_violations}/{total}"),
        ]
        label_width = max(len(label) for label, _ in summary)
        print(f"Compared {total} scenario(s), {comparable} with numbers on both sides:")
        for label, value in summary:
            print(f"  {label:<{label_width}} : {value}")

    for scenario_id in only_left:
        print(f"  only in {left_name}: {scenario_id}")
    for scenario_id in only_right:
        print(f"  only in {right_name}: {scenario_id}")

    if drift_failures:
        print()
        print(f"Exceeded --max-weight-drift {max_weight_drift}:")
        for failure in drift_failures:
            print(f"  {failure}")
        return 1

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("left", help="First report, e.g. the cloud run")
    parser.add_argument("right", help="Second report, e.g. the on-device run")
    parser.add_argument(
        "--max-weight-drift",
        type=float,
        default=None,
        help="Exit non-zero if any scenario's weights differ by more than this",
    )
    args = parser.parse_args()

    return compare(
        load_report(args.left),
        load_report(args.right),
        args.max_weight_drift,
    )


if __name__ == "__main__":
    sys.exit(main())
