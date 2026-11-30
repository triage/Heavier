"""Review assembly, with the model replaced by a fake judge.

The model contributes muscle groups and the persona; everything else is
computed. These tests pin how its answer is merged — and that a failed or
misbehaving model can't corrupt the figures.
"""
from history_db import build_db
from year_review_core import (
    REVIEW_SCHEMA_VERSION,
    ExerciseClassification,
    Persona,
    YearReviewJudgement,
    build_review,
    clean_persona,
)
from year_review_prompt import (
    MAX_EXERCISES_TO_CLASSIFY,
    MAX_PERSONA_TITLE_CHARS,
    build_user_prompt,
)


# Real exercise ids, as the app sends them: `ex-` and an uppercase UUID. The
# first version of these tests used ids like "squat", which hid that the model
# could not echo real ones back reliably.
SQUAT = "ex-3F2504E0-4F89-41D3-9A0C-0305E82C3301"
BENCH = "ex-9B1DEB4D-3B7D-4BAD-9BDD-2B0D7B3DCB6D"


def _conn():
    exercises = [
        {"id": SQUAT, "name": "Sentadilla", "movementType": "legs"},
        {"id": BENCH, "name": "ベンチプレス", "movementType": "push"},
    ]
    lifts = []
    for week in range(12):
        day = f"2026-{1 + week // 4:02d}-{1 + 7 * (week % 4):02d}"
        lifts.append({"id": f"s-{week}", "exerciseId": SQUAT, "day": day,
                      "sets": 3, "reps": 5, "weight": 100.0 + week})
        lifts.append({"id": f"b-{week}", "exerciseId": BENCH, "day": day,
                      "sets": 1, "reps": 5, "weight": 60.0})
    return build_db({"units": "kg", "exercises": exercises, "lifts": lifts})


def _judge(judgement):
    calls = []

    def judge(prompt):
        calls.append(prompt)
        return judgement, None

    judge.calls = calls
    return judge


def test_review_merges_model_judgement_with_exact_figures():
    judgement = YearReviewJudgement(
        classifications=[
            ExerciseClassification(n=1, muscleGroup="legs"),
            ExerciseClassification(n=2, muscleGroup="chest"),
        ],
        persona=Persona(title="El Rey de la Sentadilla", description="  Nunca faltaste al día de pierna. "),
    )
    review, _ = build_review(_conn(), year=2026, through="2026-03-31", units="kg",
                             language="es-MX", judge=_judge(judgement))

    assert review["schemaVersion"] == REVIEW_SCHEMA_VERSION
    assert review["year"] == 2026 and review["units"] == "kg"
    assert review["trainingDays"] == 12
    assert review["muscleGroups"] == [
        {"muscleGroup": "legs", "sets": 36, "fraction": 0.75},
        {"muscleGroup": "chest", "sets": 12, "fraction": 0.25},
    ]
    assert review["persona"] == {
        "title": "El Rey de la Sentadilla",
        "description": "Nunca faltaste al día de pierna.",
    }


def test_invented_numbers_cannot_add_sets_and_skipped_ones_fall_back():
    judgement = YearReviewJudgement(
        classifications=[
            ExerciseClassification(n=1, muscleGroup="legs"),
            ExerciseClassification(n=1, muscleGroup="arms"),   # repeated: first answer wins
            ExerciseClassification(n=99, muscleGroup="arms"),  # no such exercise
            ExerciseClassification(n=0, muscleGroup="arms"),
        ],
        persona=Persona(title="Leg Day Loyalist", description="d"),
    )
    review, _ = build_review(_conn(), year=2026, through="2026-03-31", units="kg",
                             judge=_judge(judgement))

    groups = {g["muscleGroup"]: g["sets"] for g in review["muscleGroups"]}
    assert groups == {"legs": 36, "other": 12}


def test_mostly_unclassified_drops_the_slide_rather_than_showing_other():
    # Only bench (12 of 48 sets) answered: a breakdown would be 75% `other`.
    judgement = YearReviewJudgement(
        classifications=[ExerciseClassification(n=2, muscleGroup="chest")],
        persona=Persona(title="Bench Believer", description="d"),
    )
    review, _ = build_review(_conn(), year=2026, through="2026-03-31", units="kg",
                             judge=_judge(judgement))

    assert review["muscleGroups"] is None
    assert review["persona"] is not None


def test_no_classifications_never_becomes_a_hundred_percent_other():
    judgement = YearReviewJudgement(classifications=[], persona=Persona(title="T", description="d"))
    review, _ = build_review(_conn(), year=2026, through="2026-03-31", units="kg",
                             judge=_judge(judgement))

    assert review["muscleGroups"] is None


def test_a_genuine_other_counts_as_classified():
    # Cardio really is `other`: the model answering it is not a failure.
    judgement = YearReviewJudgement(
        classifications=[
            ExerciseClassification(n=1, muscleGroup="other"),
            ExerciseClassification(n=2, muscleGroup="chest"),
        ],
        persona=Persona(title="T", description="d"),
    )
    review, _ = build_review(_conn(), year=2026, through="2026-03-31", units="kg",
                             judge=_judge(judgement))

    assert {g["muscleGroup"] for g in review["muscleGroups"]} == {"other", "chest"}


def test_prompt_numbers_exercises_instead_of_quoting_their_ids():
    conn = _conn()
    from year_review_stats import compute_year_stats, exercise_sets

    prompt = build_user_prompt(compute_year_stats(conn, "2026-03-31"), exercise_sets(conn), "")

    assert SQUAT not in prompt and BENCH not in prompt
    assert '"n": 1' in prompt and '"n": 2' in prompt


def test_model_failure_still_completes_without_its_slides():
    def failing(prompt):
        raise RuntimeError("overloaded")

    review, usage = build_review(_conn(), year=2026, through="2026-03-31", units="kg", judge=failing)

    assert usage is None
    assert review["muscleGroups"] is None and review["persona"] is None
    assert review["trainingDays"] == 12
    assert review["favoriteExercises"]


def test_persona_is_trimmed_to_fit_the_slide():
    persona = clean_persona(Persona(title="x" * 100, description="ok"))
    assert len(persona["title"]) == MAX_PERSONA_TITLE_CHARS
    assert persona["title"].endswith("…")
    assert clean_persona(Persona(title="   ", description="ok")) is None


def test_prompt_carries_names_untranslated_and_language_instruction():
    conn = _conn()
    from year_review_stats import compute_year_stats, exercise_sets

    prompt = build_user_prompt(compute_year_stats(conn, "2026-03-31"), exercise_sets(conn), "ja-JP")

    assert "Sentadilla" in prompt and "ベンチプレス" in prompt
    assert "Japanese" in prompt


def test_prompt_leaves_english_alone_and_caps_exercises():
    exercises = [{"id": f"e{i}", "name": f"E{i}", "movementType": "unknown", "sets": 1}
                 for i in range(MAX_EXERCISES_TO_CLASSIFY + 10)]
    prompt = build_user_prompt({"trainingDays": 10}, exercises, "en-GB")

    assert "IMPORTANT" not in prompt
    assert f'"E{MAX_EXERCISES_TO_CLASSIFY - 1}"' in prompt
    assert f'"E{MAX_EXERCISES_TO_CLASSIFY}"' not in prompt
