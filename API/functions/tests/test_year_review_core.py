"""Review assembly, with both model calls replaced by fakes.

The model contributes muscle groups and the persona; everything else is
computed. These tests pin how its answers are merged, that a failed or
misbehaving model can't corrupt the figures, and what the persona is allowed
to see.
"""
from types import SimpleNamespace

from history_db import build_db
from year_review_core import (
    REVIEW_SCHEMA_VERSION,
    Classifications,
    ExerciseClassification,
    Persona,
    build_review,
    clean_persona,
)
from year_review_prompt import (
    MAX_EXERCISES_TO_CLASSIFY,
    MAX_PERSONA_TITLE_CHARS,
    PERSONA_TOP_MUSCLE_GROUPS,
    build_classify_prompt,
    build_persona_prompt,
)
from year_review_stats import compute_year_stats, exercise_sets

# Real exercise ids, as the app sends them: `ex-` and an uppercase UUID. The
# first version of these tests used ids like "squat", which hid that the model
# could not echo real ones back reliably.
SQUAT = "ex-3F2504E0-4F89-41D3-9A0C-0305E82C3301"
BENCH = "ex-9B1DEB4D-3B7D-4BAD-9BDD-2B0D7B3DCB6D"
CABLE = "ex-1B4E28BA-2FA1-11D2-883F-0016D3CCA427"

THROUGH = "2026-03-31"
DEFAULT_PERSONA = Persona(title="Leg Day Loyalist", description="Never skipped it.")


def _conn():
    """Squat (36 sets), bench (12 sets), and one cable exercise done once (2 sets).

    In prompt order (most sets first): 1 = squat, 2 = bench, 3 = cable.
    """
    exercises = [
        {"id": SQUAT, "name": "Sentadilla", "movementType": "legs"},
        {"id": BENCH, "name": "ベンチプレス", "movementType": "push"},
        {"id": CABLE, "name": "Cable Crossover", "movementType": "push"},
    ]
    lifts = []
    for week in range(12):
        day = f"2026-{1 + week // 4:02d}-{1 + 7 * (week % 4):02d}"
        lifts.append({"id": f"s-{week}", "exerciseId": SQUAT, "day": day,
                      "sets": 3, "reps": 5, "weight": 100.0 + week})
        lifts.append({"id": f"b-{week}", "exerciseId": BENCH, "day": day,
                      "sets": 1, "reps": 5, "weight": 60.0})
    lifts.append({"id": "c-0", "exerciseId": CABLE, "day": "2026-02-02",
                  "sets": 2, "reps": 12, "weight": 20.0})
    return build_db({"units": "kg", "exercises": exercises, "lifts": lifts})


def _fake(output, usage=None):
    """A model call that records its prompts and returns `output`."""
    prompts = []

    def call(prompt):
        prompts.append(prompt)
        return output, usage

    call.prompts = prompts
    return call


def _failing(prompt):
    raise RuntimeError("overloaded")


def _classify(*pairs):
    return _fake(Classifications(classifications=[
        ExerciseClassification(n=n, muscleGroup=group) for n, group in pairs
    ]))


def _build(classify, write_persona=None, language=""):
    return build_review(
        _conn(), year=2026, through=THROUGH, units="kg", language=language,
        classify=classify, write_persona=write_persona or _fake(DEFAULT_PERSONA),
    )


# --------------------------------------------------------------------------
# Merging the model's answers with the exact figures
# --------------------------------------------------------------------------

def test_review_merges_model_answers_with_exact_figures():
    persona = Persona(title="El Rey de la Sentadilla", description="  Nunca faltaste al día de pierna. ")
    review, _ = _build(_classify((1, "legs"), (2, "chest"), (3, "chest")), _fake(persona), language="es-MX")

    assert review["schemaVersion"] == REVIEW_SCHEMA_VERSION
    assert review["year"] == 2026 and review["units"] == "kg"
    assert review["trainingDays"] == 13
    assert review["muscleGroups"] == [
        {"muscleGroup": "legs", "sets": 36, "fraction": 0.72},
        {"muscleGroup": "chest", "sets": 14, "fraction": 0.28},
    ]
    assert review["persona"] == {
        "title": "El Rey de la Sentadilla",
        "description": "Nunca faltaste al día de pierna.",
    }


def test_usage_is_summed_across_both_calls():
    classify = _fake(Classifications(classifications=[ExerciseClassification(n=1, muscleGroup="legs")]),
                     SimpleNamespace(input_tokens=100, output_tokens=40))
    write_persona = _fake(DEFAULT_PERSONA, SimpleNamespace(input_tokens=30, output_tokens=10))

    _, usage = _build(classify, write_persona)

    assert (usage.input_tokens, usage.output_tokens) == (130, 50)


# --------------------------------------------------------------------------
# Classification: numbered, guarded
# --------------------------------------------------------------------------

def test_invented_numbers_cannot_add_sets_and_skipped_ones_fall_back():
    review, _ = _build(_classify(
        (1, "legs"),
        (1, "arms"),   # repeated: first answer wins
        (99, "arms"),  # no such exercise
        (0, "arms"),
        (2, "chest"),
    ))

    groups = {g["muscleGroup"]: g["sets"] for g in review["muscleGroups"]}
    assert groups == {"legs": 36, "chest": 12, "other": 2}


def test_mostly_unclassified_drops_the_slide_rather_than_showing_other():
    # Only bench (12 of 50 sets) answered: a breakdown would be mostly `other`.
    review, _ = _build(_classify((2, "chest")))

    assert review["muscleGroups"] is None
    assert review["persona"] is not None


def test_no_classifications_never_becomes_a_hundred_percent_other():
    review, _ = _build(_classify())

    assert review["muscleGroups"] is None


def test_a_genuine_other_counts_as_classified():
    # Cardio really is `other`: the model answering it is not a failure.
    review, _ = _build(_classify((1, "other"), (2, "chest")))

    assert {g["muscleGroup"] for g in review["muscleGroups"]} == {"other", "chest"}


def test_classify_prompt_numbers_exercises_instead_of_quoting_their_ids():
    prompt = build_classify_prompt(exercise_sets(_conn()))

    assert SQUAT not in prompt and BENCH not in prompt
    assert '"n": 1' in prompt and '"n": 3' in prompt
    assert "Sentadilla" in prompt and "ベンチプレス" in prompt


def test_classify_prompt_caps_exercises():
    exercises = [{"id": f"e{i}", "name": f"E{i}", "movementType": "unknown", "sets": 1}
                 for i in range(MAX_EXERCISES_TO_CLASSIFY + 10)]
    prompt = build_classify_prompt(exercises)

    assert f'"E{MAX_EXERCISES_TO_CLASSIFY - 1}"' in prompt
    assert f'"E{MAX_EXERCISES_TO_CLASSIFY}"' not in prompt


# --------------------------------------------------------------------------
# Persona: written separately, from computed facts only
# --------------------------------------------------------------------------

def test_persona_sees_the_facts_not_the_whole_exercise_list():
    write_persona = _fake(DEFAULT_PERSONA)
    _build(_classify((1, "legs"), (2, "chest"), (3, "chest")), write_persona)

    prompt = write_persona.prompts[0]
    # The favorites with how often they were trained, and the computed split.
    assert "Sentadilla" in prompt and '"daysTrained": 12' in prompt
    assert '"muscleGroup": "legs"' in prompt and '"shareOfSets": 0.72' in prompt
    # No ids, and no exercise list to build a theme on beyond the favorites.
    assert SQUAT not in prompt and '"n":' not in prompt


def test_persona_is_told_about_only_the_top_muscle_groups():
    stats = {"favoriteExercises": [], "trainingDays": 10}
    groups = [{"muscleGroup": g, "sets": 1, "fraction": 0.1}
              for g in ("legs", "back", "chest", "shoulders", "arms", "core")]

    prompt = build_persona_prompt(stats, groups)

    assert prompt.count('"muscleGroup"') == PERSONA_TOP_MUSCLE_GROUPS


def test_persona_is_still_written_when_classification_failed():
    write_persona = _fake(DEFAULT_PERSONA)
    review, _ = _build(_failing, write_persona)

    assert review["muscleGroups"] is None
    assert review["persona"] == {"title": "Leg Day Loyalist", "description": "Never skipped it."}
    assert "topMuscleGroups" not in write_persona.prompts[0]


def test_persona_failure_keeps_the_muscle_groups():
    review, _ = _build(_classify((1, "legs"), (2, "chest"), (3, "chest")), _failing)

    assert review["persona"] is None
    assert review["muscleGroups"]


def test_both_failing_still_completes_with_the_figures():
    review, usage = _build(_failing, _failing)

    assert usage is None
    assert review["muscleGroups"] is None and review["persona"] is None
    assert review["trainingDays"] == 13
    assert review["favoriteExercises"]


def test_persona_prompt_language():
    stats = compute_year_stats(_conn(), THROUGH)

    assert "Japanese" in build_persona_prompt(stats, None, "ja-JP")
    assert "not English" not in build_persona_prompt(stats, None, "en-GB")


def test_persona_is_trimmed_to_fit_the_slide():
    persona = clean_persona(Persona(title="x" * 100, description="ok"))
    assert len(persona["title"]) == MAX_PERSONA_TITLE_CHARS
    assert persona["title"].endswith("…")
    assert clean_persona(Persona(title="   ", description="ok")) is None
