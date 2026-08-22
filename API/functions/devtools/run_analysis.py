"""Run the history analysis against a real exported history, locally.

Developer tool, not deployed. This is how the report's quality gets judged
before the Firestore pipeline is built around it.

Run it by path, from anywhere (the `-m devtools.run_analysis` form also works,
but only with the working directory set to `API/functions`):

    # free: shows the digest and prompt, calls nothing
    python API/functions/devtools/run_analysis.py history.json --dry-run

    # real run, ~$0.23
    ANTHROPIC_API_KEY=sk-... python API/functions/devtools/run_analysis.py history.json

The tool-call trace is the point. The acceptance criterion for this feature is
that every number in the report traces back to a tool result, so the trace is
printed alongside the report to make that checkable by eye rather than assumed.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

# Allow `python -m devtools.run_analysis` from the functions directory.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from history_analysis_tools import overview  # noqa: E402
from history_db import PayloadError, build_db  # noqa: E402

RULE = "─" * 72


def _fmt(value: Any, limit: int = 160) -> str:
    text = json.dumps(value, ensure_ascii=False, default=str) if not isinstance(value, str) else value
    text = " ".join(text.split())
    return text if len(text) <= limit else text[:limit] + f"… (+{len(text) - limit} chars)"


def print_trace(messages: list[Any]) -> int:
    """Print each tool call with its arguments and the size of what came back."""
    print(f"\n{RULE}\nTOOL CALLS\n{RULE}")
    calls = 0
    for message in messages:
        for part in message.parts:
            kind = getattr(part, "part_kind", "")
            if kind == "tool-call":
                calls += 1
                print(f"\n  [{calls}] {part.tool_name}")
                print(f"      args   {_fmt(part.args)}")
            elif kind == "tool-return":
                print(f"      result {_fmt(part.content)}")
            elif kind == "retry-prompt":
                # A rejected query the model was asked to fix — worth seeing,
                # since a burst of these means the schema prompt needs work.
                print(f"      RETRY  {_fmt(getattr(part, 'content', ''))}")
    if calls == 0:
        print("\n  (none — the model answered from the seed digest alone)")
    return calls


def print_cost(usage: Any, model_id: str) -> None:
    from usage_logger import _compute_cost

    inp = getattr(usage, "input_tokens", 0) or 0
    out = getattr(usage, "output_tokens", 0) or 0
    cache_read = getattr(usage, "cache_read_tokens", 0) or 0
    cache_write = getattr(usage, "cache_write_tokens", 0) or 0

    print(f"\n{RULE}\nUSAGE\n{RULE}")
    print(f"  model         {model_id}")
    print(f"  input         {inp:,}")
    print(f"  output        {out:,}")
    if cache_read or cache_write:
        print(f"  cache read    {cache_read:,}")
        print(f"  cache write   {cache_write:,}")
    try:
        print(f"  cost          ${_compute_cost(model_id, inp, out):.4f}")
    except Exception:  # noqa: BLE001 — a missing pricing row shouldn't kill the run
        print("  cost          (no pricing row for this model)")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run the history analysis on a real export.")
    parser.add_argument("payload", type=Path, help="history.json from devtools.coredata_export")
    parser.add_argument("--model", default=None,
                        help="Override the model, e.g. claude-fable-5, to A/B quality against cost")
    parser.add_argument("--dry-run", action="store_true",
                        help="Print the digest and prompt and exit. Makes no API call.")
    parser.add_argument("--language", default="", help="preferredLanguage, e.g. es")
    parser.add_argument("--notes", default="", help="User context, as the app would send")
    parser.add_argument("--save", type=Path, default=None, help="Write the report to a file")
    args = parser.parse_args(argv)

    try:
        payload = json.loads(args.payload.read_text())
        conn = build_db(payload)
    except (OSError, json.JSONDecodeError) as exc:
        print(f"error: could not read {args.payload}: {exc}", file=sys.stderr)
        return 1
    except PayloadError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    digest = overview(conn)
    if digest.get("empty"):
        print("error: that export contains no lifts.", file=sys.stderr)
        return 1

    import history_analysis_core as core

    prompt = core.build_user_prompt(digest, args.language, args.notes)

    print(f"{RULE}\nSEED DIGEST\n{RULE}")
    print(json.dumps(digest, ensure_ascii=False, indent=2))

    coverage = digest["movement_type_coverage"]["classified_fraction"]
    if coverage < core.MIN_CLASSIFIED_FRACTION:
        print(
            f"\n  NOTE: movement type known for only {coverage:.0%} of set-groups. "
            "The prompt will tell the model to caveat push/pull/legs/core conclusions."
        )

    if args.dry_run:
        print(f"\n{RULE}\nPROMPT ({len(prompt):,} chars, ~{len(prompt) // 3.4:,.0f} tokens)\n{RULE}")
        print(prompt)
        print(f"\n{RULE}\nDry run — nothing was sent. Drop --dry-run to spend ~$0.23.")
        return 0

    model_id = args.model or None
    print(f"\n{RULE}\nRunning… (12–14 tool calls, expect 45–110s)\n{RULE}")

    agent = core.AGENT()
    try:
        result = agent.run_sync(
            prompt,
            deps=conn,
            usage_limits=core.USAGE_LIMITS,
            **({"model": model_id} if model_id else {}),
        )
    except Exception as exc:  # noqa: BLE001 — surface the real failure to a human
        print(f"\nrun failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 1

    calls = print_trace(result.all_messages())

    print(f"\n{RULE}\nREPORT\n{RULE}\n")
    print(result.output)

    print_cost(result.usage(), model_id or "claude-opus-5")
    print(f"  tool calls    {calls}")

    if args.save:
        args.save.write_text(result.output)
        print(f"\n  saved to      {args.save}")

    print(
        f"\n{RULE}\nCheck every number in the report against the tool calls above.\n"
        "Any figure that isn't traceable to one is the bug this design exists to prevent."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
