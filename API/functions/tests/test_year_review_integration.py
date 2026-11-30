"""Integration tests for the Year in Review's model calls.

Hit the real Anthropic API and require ANTHROPIC_API_KEY.

Run with: ANTHROPIC_API_KEY=sk-... pytest -m integration
"""
import os
import re

import pytest

from history_db import build_db
from year_review_core import (
    build_review,
    classified_groups,
    classify_with_model,
    clean_persona,
    persona_with_model,
)
from year_review_prompt import build_classify_prompt, build_persona_prompt
from year_review_stats import compute_year_stats, exercise_sets

pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(not os.environ.get("ANTHROPIC_API_KEY"), reason="ANTHROPIC_API_KEY not set"),
]

THROUGH = "2026-03-31"

# Names in several languages and scripts, with the group each must land in,
# keyed by real-shaped ids (`ex-` + uppercase UUID), exactly as the app sends
# them. Short ids here once hid a bug that turned every real review 100% `other`.
EXERCISES = {
    "ex-3F2504E0-4F89-41D3-9A0C-0305E82C3301": ("Sentadilla trasera", "legs"),
    "ex-9B1DEB4D-3B7D-4BAD-9BDD-2B0D7B3DCB6D": ("Жим лёжа", "chest"),
    "ex-1B4E28BA-2FA1-11D2-883F-0016D3CCA427": ("Klimmzüge", "back"),
    "ex-6FA459EA-EE8A-3CA4-894E-DB77E160355E": ("OHP", "shoulders"),
    "ex-886313E1-3B8A-5372-9B90-0C9AEE199E5D": ("バーベルカール", "arms"),
    "ex-C9BF9E57-1685-4C89-BAFB-FF5AF830BE8A": ("Planche abdominale", "core"),
    "ex-A8098C1A-F86E-11DA-BD1A-00112444BE1E": ("Remo con barra", "back"),
}
PLANK = "ex-C9BF9E57-1685-4C89-BAFB-FF5AF830BE8A"


def _day(n: int) -> str:
    return f"2026-{1 + n // 4:02d}-{1 + 7 * (n % 4):02d}"


def _conn():
    exercises = [{"id": i, "name": name, "movementType": None} for i, (name, _) in EXERCISES.items()]
    lifts = []
    for n in range(12):
        for i in EXERCISES:
            lifts.append({"id": f"{i}-{n}", "exerciseId": i, "day": _day(n),
                          "sets": 3, "reps": 8, "weight": 0.0 if i == PLANK else 50.0 + n})
    return build_db({"units": "kg", "exercises": exercises, "lifts": lifts})


def test_classifies_multilingual_names_by_real_ids():
    conn = _conn()
    classifications, _ = classify_with_model(build_classify_prompt(exercise_sets(conn)))

    groups = classified_groups(classifications, exercise_sets(conn))
    assert groups == {i: group for i, (_, group) in EXERCISES.items()}


@pytest.mark.parametrize("language,script", [
    ("es-ES", None),
    ("ja-JP", re.compile(r"[぀-ヿ一-鿿]")),
    ("ru-RU", re.compile(r"[Ѐ-ӿ]")),
])
def test_persona_is_written_in_the_users_language_without_numbers(language, script):
    stats = compute_year_stats(_conn(), THROUGH)
    persona, _ = persona_with_model(build_persona_prompt(stats, None, language))

    cleaned = clean_persona(persona)
    assert cleaned and cleaned["title"]
    assert not re.search(r"\d", cleaned["title"] + cleaned["description"]), "persona must not quote numbers"
    if script is not None:
        assert script.search(cleaned["title"] + cleaned["description"])


def test_persona_is_built_on_the_favorites_not_the_long_tail():
    """A tester's favorites were hip thrusts and incline press, with some cable
    work on the side, and the persona called them "The Cable Machine Maestro".
    Here the favorites dominate and six cable exercises are done once each.
    """
    favorites = {
        "ex-11111111-1111-4111-8111-111111111111": "Barbell Hip Thrust",
        "ex-22222222-2222-4222-8222-222222222222": "Incline Bench Press",
    }
    cables = {
        f"ex-3333333{k}-3333-4333-8333-33333333333{k}": name
        for k, name in enumerate([
            "Cable Crossover", "Cable Lateral Raise", "Cable Row",
            "Cable Triceps Pushdown", "Cable Curl", "Cable Woodchopper",
        ])
    }
    exercises = [{"id": i, "name": name, "movementType": None} for i, name in {**favorites, **cables}.items()]
    lifts = []
    for n in range(12):
        for i in favorites:
            lifts.append({"id": f"{i}-{n}", "exerciseId": i, "day": _day(n),
                          "sets": 4, "reps": 8, "weight": 80.0 + n})
    for i in cables:
        lifts.append({"id": f"{i}-0", "exerciseId": i, "day": _day(5), "sets": 2, "reps": 12, "weight": 15.0})
    conn = build_db({"units": "kg", "exercises": exercises, "lifts": lifts})

    review, usage = build_review(conn, year=2026, through=THROUGH, units="kg", language="en-US")

    assert usage is not None
    persona = review["persona"]
    assert persona is not None
    # English on purpose: this checks the model's output, not parses user input.
    assert "cable" not in (persona["title"] + " " + persona["description"]).lower(), persona


def test_build_review_end_to_end():
    review, usage = build_review(_conn(), year=2026, through=THROUGH, units="kg", language="de-DE")

    assert usage is not None, "a model call failed and the review degraded"
    assert review["persona"] is not None
    assert review["muscleGroups"], "the muscle group slide was dropped"
    assert abs(sum(g["fraction"] for g in review["muscleGroups"]) - 1) < 0.01
    # Every exercise here has a clear group: none of it may land in `other`.
    assert "other" not in {g["muscleGroup"] for g in review["muscleGroups"]}
