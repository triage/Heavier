"""Prompts for the Year in Review's two model calls.

Kept free of pydantic-ai and Firebase, like `history_analysis_prompt.py`, so the
prompts can be inspected and unit-tested with nothing installed.

The model does two jobs code can't, in two separate calls:

1. **Classify each exercise into a muscle group.** Exercise names are whatever
   the user typed, in any language ("Sentadilla", "Жим лёжа", "ベンチプレス"),
   so this cannot be a lookup table.
2. **Write a short "lifter persona"** — the Spotify-style personality headline
   — in the user's language, from facts computed in code.

They are separate on purpose. Written in the same call as the classification,
the persona saw the whole exercise list but not the split, picked a theme from
the long tail ("The Cable Machine Maestro" for someone whose favorites were
hip thrusts and incline press), then justified it with exercises that didn't
support it. The persona now sees only the computed facts, most telling first.

Neither call produces a figure shown on a slide: every number comes from
`year_review_stats.py`, and the persona is told not to quote any.
"""
from __future__ import annotations

import json
from typing import Any

from utils import response_language_name

# Fixed, language-neutral codes. The client localizes them; the server only
# ever validates against this list.
MUSCLE_GROUPS = ("chest", "back", "shoulders", "arms", "legs", "core", "full_body", "other")
FALLBACK_MUSCLE_GROUP = "other"

# How many exercises are sent for classification. A year rarely has more than a
# few dozen; past this the tail is a handful of sets each and lands in `other`,
# which keeps a pathological history from blowing the output budget.
MAX_EXERCISES_TO_CLASSIFY = 150

# Upper bounds on the persona, enforced after the call as well as asked for in
# the prompt: it is shown in large type on one slide and must fit.
MAX_PERSONA_TITLE_CHARS = 40
MAX_PERSONA_DESCRIPTION_CHARS = 220

# How many muscle groups the persona is told about. The top few are the
# lifter's identity; the rest is noise it would be tempted to build a theme on.
PERSONA_TOP_MUSCLE_GROUPS = 3


CLASSIFY_SYSTEM_PROMPT = f"""
You classify the exercises a weightlifter logged in Heavier, a weightlifting
app, into ONE primary muscle group each.

Allowed codes, exactly as written: {", ".join(MUSCLE_GROUPS)}

- chest: bench press, push-ups, chest fly, dips done for chest
- back: rows, pull-ups, chin-ups, lat pulldown, deadlift
- shoulders: overhead press, lateral raise, face pull, upright row
- arms: curls, triceps extensions, skull crushers, triceps pushdown
- legs: squats, lunges, leg press, hip thrust, calf raise, Romanian deadlift
- core: planks, crunches, sit-ups, leg raises, ab wheel
- full_body: clean, snatch, thruster, burpee, kettlebell swing
- other: cardio, mobility, or anything you genuinely cannot place

Exercise names are user-typed and can be in ANY language or script, with typos
and abbreviations: "Sentadilla" and "Kniebeuge" are legs, "Жим лёжа" and
"ベンチプレス" are chest, "Klimmzüge" and "Dominadas" are back, "OHP" is
shoulders. Classify by meaning; never translate or rewrite the names. The
`movementType` hint (push / pull / legs / core / unknown) may help but can be
wrong or missing. Each exercise has a number `n`: return every `n` you were
given, exactly once, with its muscle group.
""".strip()


PERSONA_SYSTEM_PROMPT = f"""
You write the "lifter persona" for a weightlifter's Year in Review in Heavier,
a weightlifting app: a playful identity for their year, like a music-streaming
recap's listening personality.

You get facts computed from their training log, most telling first: their
favorite exercises (by days trained), their top muscle groups (by share of
sets), their most improved exercises, and how consistent they were.

## The rule that matters most

The persona must be TRUE of those facts. Build it on the strongest one — the
favorites, or a dominant muscle group — and nothing else:

- Never invent a theme the facts don't show. Don't name equipment (cables,
  machines, dumbbells, kettlebells), a training style, or a gym habit unless
  the favorite exercises themselves clearly are that. "The Cable Machine
  Maestro" is wrong for someone whose favorites are hip thrusts and incline
  press, whatever else they did.
- The description may mention only exercises from the facts you were given,
  by the names exactly as given, and they must support the title.

## Form

- `title`: 2 to 4 words, at most {MAX_PERSONA_TITLE_CHARS} characters. e.g.
  "The Pull Day Purist", "Leg Day Loyalist", "El Arquitecto del Press",
  "Der Kniebeugen-Kaiser".
- `description`: one or two upbeat sentences, at most
  {MAX_PERSONA_DESCRIPTION_CHARS} characters, explaining the title.
- Do NOT include any numbers, counts, weights, or percentages. The app shows
  those itself, formatted for the user's locale; a number here would contradict
  or duplicate them.
- Celebratory and warm. Never critical, never medical advice.
- Exercise names can be in any language; never translate them.
""".strip()


def exercises_to_classify(exercises: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The exercises the model is asked about, in prompt order: exercise
    number `n` in the prompt is `exercises_to_classify(...)[n - 1]`."""
    return exercises[:MAX_EXERCISES_TO_CLASSIFY]


def build_classify_prompt(exercises: list[dict[str, Any]]) -> str:
    """The classification turn: every exercise trained this year, numbered.

    Numbered rather than keyed by the exercise id. Real ids are `ex-<UUID>`,
    and a model that has to echo forty opaque characters back gets some wrong;
    each one it garbled silently became `other`, up to a breakdown of 100%
    `other`. A small integer is copied reliably, and `exercises_to_classify`
    maps it back.
    """
    to_classify = [
        {"n": n, "name": e["name"], "movementType": e["movementType"], "sets": e["sets"]}
        for n, e in enumerate(exercises_to_classify(exercises), start=1)
    ]
    return (
        "Exercises trained this year, most sets first. Classify every one:\n\n"
        "```json\n" + json.dumps(to_classify, ensure_ascii=False, indent=2) + "\n```"
    )


def persona_facts(stats: dict[str, Any], muscle_groups: list[dict[str, Any]] | None) -> dict[str, Any]:
    """The only things the persona may be built on, most telling first.

    Numbers are included so the model can judge what stands out; it is told
    not to repeat them.
    """
    facts: dict[str, Any] = {
        "favoriteExercises": [
            {"name": e["name"], "daysTrained": e["days"]} for e in stats.get("favoriteExercises") or []
        ],
    }
    if muscle_groups:
        facts["topMuscleGroups"] = [
            {"muscleGroup": g["muscleGroup"], "shareOfSets": g["fraction"]}
            for g in muscle_groups[:PERSONA_TOP_MUSCLE_GROUPS]
        ]
    if stats.get("mostImproved"):
        facts["mostImproved"] = [
            {"name": e["name"], "fractionGained": e["fractionGained"]} for e in stats["mostImproved"]
        ]
    facts["consistency"] = {
        "trainingDays": stats.get("trainingDays"),
        "averageDaysPerWeek": stats.get("averageDaysPerWeek"),
        "longestWeekStreak": stats.get("longestWeekStreak"),
    }
    return facts


def build_persona_prompt(
    stats: dict[str, Any],
    muscle_groups: list[dict[str, Any]] | None,
    preferred_language: str = "",
) -> str:
    """The persona turn: the computed facts, and the language to write in."""
    sections = [
        "Facts about this lifter's year (do not quote the numbers):",
        "```json\n" + json.dumps(persona_facts(stats, muscle_groups), ensure_ascii=False, indent=2) + "\n```",
    ]
    language_name = response_language_name(preferred_language)
    if language_name:
        sections.append(
            f"IMPORTANT: write the persona title and description in {language_name}, not English."
        )
    sections.append("Write the persona now.")
    return "\n\n".join(sections)
