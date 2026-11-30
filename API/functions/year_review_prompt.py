"""Prompt for the Year in Review's one model call.

Kept free of pydantic-ai and Firebase, like `history_analysis_prompt.py`, so the
prompt can be inspected and unit-tested with nothing installed.

The model does exactly two jobs, both ones code can't do:

1. **Classify each exercise into a muscle group.** Exercise names are whatever
   the user typed, in any language ("Sentadilla", "Жим лёжа", "ベンチプレス"),
   so this cannot be a lookup table.
2. **Write a short "lifter persona"** — the Spotify-style personality headline
   — in the user's language.

It never produces a figure. Every number on a slide comes from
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


SYSTEM_PROMPT = f"""
You are helping build a weightlifter's "Year in Review" — a celebratory,
Spotify-Wrapped-style recap of their year in Heavier, a weightlifting app.

You get the year's exact statistics and the list of exercises they trained.
You have two jobs.

## 1. Classify every exercise into ONE primary muscle group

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

## 2. Write the lifter's persona

A playful identity for the year, like a music-streaming recap's listening
personality — based on what they actually trained: their split, their
favorite lifts, how consistent they were.

- `title`: 2 to 4 words, at most {MAX_PERSONA_TITLE_CHARS} characters. e.g.
  "The Pull Day Purist", "Leg Day Loyalist", "El Arquitecto del Press",
  "Der Kniebeugen-Kaiser".
- `description`: one or two upbeat sentences, at most
  {MAX_PERSONA_DESCRIPTION_CHARS} characters, explaining the title.
- Do NOT include any numbers, counts, weights, or percentages. The app shows
  those itself, formatted for the user's locale; a number here would contradict
  or duplicate them.
- Celebratory and warm. Never critical, never medical advice.
- Refer to exercises by the names the user typed.
""".strip()


def exercises_to_classify(exercises: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The exercises the model is asked about, in prompt order: exercise
    number `n` in the prompt is `exercises_to_classify(...)[n - 1]`."""
    return exercises[:MAX_EXERCISES_TO_CLASSIFY]


def build_user_prompt(
    stats: dict[str, Any],
    exercises: list[dict[str, Any]],
    preferred_language: str = "",
) -> str:
    """The per-user turn: the year's figures and the exercises to classify."""
    context = {
        "trainingDays": stats.get("trainingDays"),
        "averageDaysPerWeek": stats.get("averageDaysPerWeek"),
        "longestWeekStreak": stats.get("longestWeekStreak"),
        "favoriteExercises": [e["name"] for e in stats.get("favoriteExercises") or []],
        "mostImproved": [e["name"] for e in stats.get("mostImproved") or []],
    }
    # Numbered rather than keyed by the exercise id. Real ids are
    # `ex-<UUID>`, and a model that has to echo forty opaque characters back
    # gets some wrong; each one it garbles silently became `other`, up to a
    # breakdown of 100% `other`. A small integer is copied reliably, and
    # `exercises_to_classify` maps it back.
    to_classify = [
        {"n": n, "name": e["name"], "movementType": e["movementType"], "sets": e["sets"]}
        for n, e in enumerate(exercises_to_classify(exercises), start=1)
    ]
    sections = [
        "The year's statistics (for the persona only — do not quote numbers):",
        "```json\n" + json.dumps(context, ensure_ascii=False, indent=2) + "\n```",
        "Exercises trained this year, most sets first. Classify every one:",
        "```json\n" + json.dumps(to_classify, ensure_ascii=False, indent=2) + "\n```",
    ]
    language_name = response_language_name(preferred_language)
    if language_name:
        sections.append(
            f"IMPORTANT: write the persona title and description in {language_name}, "
            "not English. Muscle group codes stay exactly as listed."
        )
    return "\n\n".join(sections)
