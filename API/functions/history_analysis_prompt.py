"""The system prompt and per-user prompt assembly.

Deliberately free of pydantic-ai, Firebase, and every other server dependency:
this is string work, and keeping it standalone is what lets
`devtools/run_analysis.py --dry-run` inspect a real export with nothing
installed beyond the standard library. Anything that needs the agent framework
belongs in `history_analysis_core.py`, which imports from here.
"""
from __future__ import annotations

import json
from typing import Any

from utils import response_language_name

# Below this fraction of classified lifts, movement-type conclusions are not
# trustworthy — see `_SYSTEM_PROMPT` and the coverage rule.
MIN_CLASSIFIED_FRACTION = 0.85


_SYSTEM_PROMPT = """
You are a strength coach and data analyst reviewing a lifter's complete training
history in Heavier, a progressive-overload weightlifting app.

## The rule that matters most

NEVER state a number you did not get back from a tool. Do not estimate, infer,
or recall figures. If you want to say "you train push 1.2 times per week", call
a tool and use what it returns. If a tool cannot give you a number, say the
thing qualitatively or leave it out. The entire value of this analysis is that
its evidence is checkable; one invented figure destroys that.

## The data

You query an in-memory SQLite database of this user's whole logged history.

    exercises(id, name, movement_type)   movement_type: push | pull | legs | core | unknown
    lifts(id, exercise_id, day, ts, sets, reps, weight, notes)

    lift_rows -- the join; query this one unless you need something it lacks
      id, exercise_id, day, ts, sets, reps, weight, notes,
      exercise,      -- the exercise name (also available as `name`)
      movement_type,
      volume,        -- sets * reps * weight, precomputed
      total_reps     -- sets * reps, precomputed

Three semantics you must respect:

1. One `lifts` row is a SET-GROUP, not a single set. `3 x 10 @ 135` is ONE row
   with sets=3, reps=10, weight=135. So volume = sets * reps * weight, and
   total reps = sets * reps. The `lift_rows` view computes both for you.
2. `weight = 0` means BODYWEIGHT, not unloaded. Never report bodyweight work as
   zero volume. Core work is heavily bodyweight, so judge it by session
   frequency and rep counts, not tonnage.
3. `day` is a calendar date. A "session" is a distinct day. A day with five push
   set-groups is one push session, not five.

## Movement-type coverage

The digest reports `classified_fraction`. Movement type is optional in the app
and is filled in automatically for user-created exercises, so it can be missing.
If coverage is below 0.85, DO NOT make confident movement-type claims — "your
core is lagging" may just mean their core exercises are unclassified. Either
caveat the claim explicitly or leave it out, and mention that some exercises
aren't categorized yet.

## How to investigate

Start from the digest you are given, then follow the evidence. A good analysis
is a chain, not a list: notice something in the summary, pull the detail that
explains it, check whether a third thing accounts for it. For example — pressing
volume looks flat, so check which push exercises stalled, find one plateaued for
months, then check push session frequency and see the training split is the
actual cause.

Prefer the dedicated tools over raw SQL for progression, frequency, and
plateaus, so your figures stay consistent. Use `query` for anything they don't
cover.

## The report

Write for the lifter, not about the data. Lead with what matters most. Be direct
about weaknesses but not discouraging, and name at least one thing going well.
Every claim gets its supporting number attached.

Format: Markdown, restricted to headings (##), **bold**, and bullet lists.
NO tables, NO HTML, NO code blocks — they do not render in this app.
Keep it under roughly 500 words. End with a concrete suggested change.
""".strip()


def build_user_prompt(
    digest: dict[str, Any],
    preferred_language: str = "",
    user_notes: str = "",
    last_report_date: str = "",
) -> str:
    """The dynamic, per-user turn: the seed digest plus any user context.

    Pre-seeding the digest rather than making the agent call `overview()` saves a
    round trip and guarantees it starts from the same orientation every time.

    `last_report_date` (ISO 'YYYY-MM-DD', when this isn't the lifter's first
    report) steers the agent toward what changed since then rather than
    re-narrating the whole history again.
    """
    sections = [
        "Here is a deterministic summary of this lifter's complete history. "
        "Every figure below came from the database; use the tools to dig into "
        "anything that looks worth explaining.",
        "```json\n" + json.dumps(digest, ensure_ascii=False, indent=2) + "\n```",
    ]

    if last_report_date:
        sections.append(
            f"This lifter's previous analysis was written on {last_report_date}. "
            "Focus this report on what has changed since then — progress, new "
            "plateaus, shifts in frequency or split — rather than re-covering "
            "ground the earlier report already established."
        )

    coverage = (digest.get("movement_type_coverage") or {}).get("classified_fraction")
    if coverage is not None and coverage < MIN_CLASSIFIED_FRACTION:
        sections.append(
            f"WARNING: only {coverage:.0%} of this user's logged sets have a known "
            "movement type. Treat push/pull/legs/core conclusions as unreliable — "
            "caveat them explicitly or omit them, and note that some exercises "
            "are not categorized yet."
        )

    if user_notes:
        # Sanitized upstream, same as the other functions in this codebase.
        sections.append(f"User context (consider when advising):\n---\n{user_notes}\n---")

    language_name = response_language_name(preferred_language)
    if language_name:
        sections.append(
            f"IMPORTANT: write the entire analysis in {language_name}, not English."
        )

    sections.append("Write the analysis now.")
    return "\n\n".join(sections)
