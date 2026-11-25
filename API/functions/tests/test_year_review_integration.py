"""Integration tests for the Year in Review's model call.

Hit the real Anthropic API and require ANTHROPIC_API_KEY.

Run with: ANTHROPIC_API_KEY=sk-... pytest -m integration
"""
import os
import re

import pytest

from history_db import build_db
from year_review_core import build_review, clean_persona, judge_with_model
from year_review_prompt import build_user_prompt
from year_review_stats import compute_year_stats, exercise_sets

pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(not os.environ.get("ANTHROPIC_API_KEY"), reason="ANTHROPIC_API_KEY not set"),
]

# Names in several languages and scripts, with the group each must land in.
EXERCISES = {
    "sq": ("Sentadilla trasera", "legs"),
    "bp": ("Жим лёжа", "chest"),
    "pu": ("Klimmzüge", "back"),
    "ohp": ("OHP", "shoulders"),
    "curl": ("バーベルカール", "arms"),
    "plank": ("Planche abdominale", "core"),
    "row": ("Remo con barra", "back"),
}


def _conn():
    exercises = [{"id": i, "name": name, "movementType": None} for i, (name, _) in EXERCISES.items()]
    lifts = []
    for n in range(12):
        day = f"2026-{1 + n // 4:02d}-{1 + 7 * (n % 4):02d}"
        for i in EXERCISES:
            lifts.append({"id": f"{i}-{n}", "exerciseId": i, "day": day,
                          "sets": 3, "reps": 8, "weight": 0.0 if i == "plank" else 50.0 + n})
    return build_db({"units": "kg", "exercises": exercises, "lifts": lifts})


@pytest.mark.parametrize("language,script", [
    ("es-ES", None),
    ("ja-JP", re.compile(r"[\u3040-\u30ff\u4e00-\u9fff]")),
    ("ru-RU", re.compile(r"[\u0400-\u04ff]")),
])
def test_classifies_multilingual_names_and_writes_persona_in_language(language, script):
    conn = _conn()
    prompt = build_user_prompt(compute_year_stats(conn, "2026-03-31"), exercise_sets(conn), language)

    judgement, _ = judge_with_model(prompt)

    groups = {c.id: c.muscleGroup for c in judgement.classifications}
    assert groups == {i: group for i, (_, group) in EXERCISES.items()}

    persona = clean_persona(judgement.persona)
    assert persona and persona["title"]
    assert not re.search(r"\d", persona["title"] + persona["description"]), "persona must not quote numbers"
    if script is not None:
        assert script.search(persona["title"] + persona["description"])


def test_build_review_end_to_end():
    review, usage = build_review(_conn(), year=2026, through="2026-03-31", units="kg", language="de-DE")

    assert usage is not None, "model call failed and the review degraded"
    assert review["persona"] is not None
    assert abs(sum(g["fraction"] for g in review["muscleGroups"]) - 1) < 0.01
