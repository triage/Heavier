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
import time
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
        # Imported here, not at module scope: the run has already been paid for
        # by this point, so a pricing lookup failing must not lose the report.
        from usage_logger import _compute_cost
        print(f"  cost          ${_compute_cost(model_id, inp, out):.4f}")
    except Exception:  # noqa: BLE001 — missing pricing row or missing dependency
        print("  cost          (unavailable)")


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
    parser.add_argument("--effort", choices=("low", "medium", "high", "xhigh", "max"), default=None,
                        help="Override reasoning effort. Lower is markedly faster and cheaper; "
                             "the default is high, which can take several minutes.")
    parser.add_argument("--timeout", type=float, default=None,
                        help="Per-request timeout in seconds. Without one a stalled request "
                             "hangs until the SDK's 10-minute default.")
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

    # Prompt assembly is pure string work and lives in a module with no
    # pydantic-ai or Firebase imports, so --dry-run inspects a real export with
    # nothing installed beyond the standard library.
    import history_analysis_prompt as prompt_module

    prompt = prompt_module.build_user_prompt(digest, args.language, args.notes)

    print(f"{RULE}\nSEED DIGEST\n{RULE}")
    print(json.dumps(digest, ensure_ascii=False, indent=2))

    coverage = digest["movement_type_coverage"]["classified_fraction"]
    if coverage < prompt_module.MIN_CLASSIFIED_FRACTION:
        print(
            f"\n  NOTE: movement type known for only {coverage:.0%} of set-groups. "
            "The prompt will tell the model to caveat push/pull/legs/core conclusions."
        )

    if args.dry_run:
        print(f"\n{RULE}\nPROMPT ({len(prompt):,} chars, ~{len(prompt) // 3.4:,.0f} tokens)\n{RULE}")
        print(prompt)
        print(f"\n{RULE}\nDry run — nothing was sent. Drop --dry-run to spend ~$0.23.")
        return 0

    # Only the real run needs the agent framework. Import it here so a missing
    # dependency can be explained rather than surfacing as a bare traceback.
    try:
        import history_analysis_core as core
    except ModuleNotFoundError as exc:
        print(
            f"error: the real run needs the backend dependencies ({exc.name} is missing).\n"
            "       pip install -r API/functions/requirements.txt\n"
            "       --dry-run works without them.",
            file=sys.stderr,
        )
        return 1

    model_id = args.model or None
    started = time.monotonic()

    def elapsed() -> str:
        return f"{time.monotonic() - started:6.1f}s"

    # Live progress. Without this the process prints nothing between "Running…"
    # and the finished report, so a slow run is indistinguishable from a hang —
    # which is exactly how this first looked in practice. Adaptive thinking at
    # high effort makes each turn slow, so silence here is normal but alarming.
    async def on_event(ctx: Any, stream: Any) -> None:
        async for event in stream:
            kind = getattr(event, "event_kind", "")
            if kind == "function_tool_call":
                print(f"  {elapsed()}  → {event.part.tool_name}({_fmt(event.part.args, 90)})",
                      flush=True)
            elif kind == "function_tool_result":
                # The result lives on the part; a rejected call arrives here as a
                # RetryPromptPart instead, which is worth seeing distinctly.
                part = getattr(event, "part", None)
                content = getattr(part, "content", None)
                label = "RETRY" if type(part).__name__ == "RetryPromptPart" else "←    "
                print(f"  {elapsed()}  {label} {_fmt(content, 90)}", flush=True)

    agent = core.AGENT()
    settings = core.model_settings()
    if args.effort:
        settings = dict(settings)
        settings["anthropic_effort"] = args.effort
    if args.timeout:
        settings = dict(settings)
        settings["timeout"] = args.timeout

    print(f"\n{RULE}\nRunning — model={model_id or 'claude-opus-5'} "
          f"effort={settings.get('anthropic_effort')}\n"
          f"Adaptive thinking makes turns slow; several minutes is normal.\n{RULE}", flush=True)

    try:
        result = agent.run_sync(
            prompt,
            deps=conn,
            usage_limits=core.USAGE_LIMITS,
            model_settings=settings,
            event_stream_handler=on_event,
            **({"model": model_id} if model_id else {}),
        )
    except KeyboardInterrupt:
        print(f"\ninterrupted after {elapsed()}. Partial spend is not recoverable.",
              file=sys.stderr)
        return 130
    except Exception as exc:  # noqa: BLE001 — surface the real failure to a human
        print(f"\nrun failed after {elapsed()}: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 1

    print(f"\n  done in {elapsed()}")
    calls = print_trace(result.all_messages())

    print(f"\n{RULE}\nREPORT\n{RULE}\n")
    print(result.output)

    # `usage` is a property in pydantic-ai 2.x and was a method in earlier
    # versions. Tolerate both: this runs after the API has already been paid
    # for, so an accessor mismatch must not be what loses the report.
    # Save before anything else that could fail. The run is already paid for by
    # this point, so persisting the report takes precedence over reporting cost.
    if args.save:
        args.save.write_text(result.output)
        print(f"\n  saved to      {args.save}")

    usage = result.usage() if callable(result.usage) else result.usage
    print_cost(usage, model_id or "claude-opus-5")
    print(f"  tool calls    {calls}")

    print(
        f"\n{RULE}\nCheck every number in the report against the tool calls above.\n"
        "Any figure that isn't traceable to one is the bug this design exists to prevent."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
