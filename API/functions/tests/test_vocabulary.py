# Returns exact match when query has high similarity score above MINIMUM_FUZZY_SCORE
from vocabulary import fuzzy_match


def test_returns_match_with_high_similarity():
    names = ["Seated dumbbell shoulder press", "Dumbbell Bench Press", "Dumbbell Bench Press With Neutral Grip"]
    query = "Dumbball bench press"

    result = fuzzy_match(query, names)

    assert result == "Dumbbell Bench Press"

# --- vocabulary cache ----------------------------------------------------------

from unittest.mock import MagicMock, patch

import pytest

import vocabulary


@pytest.fixture
def vocabulary_doc():
    vocabulary._reset_cache()
    doc = MagicMock()
    doc.get.return_value.to_dict.return_value = {"exercises": ["Bench Press", "Sentadilla", "スクワット"]}
    with patch.object(vocabulary, "vocabulary_document", return_value=doc):
        yield doc
    vocabulary._reset_cache()


def test_vocabulary_read_once_within_ttl(vocabulary_doc):
    clock = [0.0]
    first = vocabulary.vocabulary_get_exercises(clock=lambda: clock[0])
    clock[0] = vocabulary.Constants.CACHE_TTL_SECONDS - 1
    second = vocabulary.vocabulary_get_exercises(clock=lambda: clock[0])

    assert first == second == ["Bench Press", "Sentadilla", "スクワット"]
    assert vocabulary_doc.get.call_count == 1


def test_vocabulary_reread_after_ttl(vocabulary_doc):
    clock = [0.0]
    vocabulary.vocabulary_get_exercises(clock=lambda: clock[0])
    clock[0] = vocabulary.Constants.CACHE_TTL_SECONDS + 1
    vocabulary.vocabulary_get_exercises(clock=lambda: clock[0])

    assert vocabulary_doc.get.call_count == 2


def test_callers_cannot_change_the_cached_list(vocabulary_doc):
    vocabulary.vocabulary_get_exercises(clock=lambda: 0.0).append("Kniebeuge")
    assert "Kniebeuge" not in vocabulary.vocabulary_get_exercises(clock=lambda: 0.0)


def test_failed_read_raises_and_is_not_cached(vocabulary_doc):
    vocabulary_doc.get.side_effect = RuntimeError("firestore down")
    with pytest.raises(RuntimeError):
        vocabulary.vocabulary_get_exercises(clock=lambda: 0.0)

    vocabulary_doc.get.side_effect = None
    assert vocabulary.vocabulary_get_exercises(clock=lambda: 0.0) == ["Bench Press", "Sentadilla", "スクワット"]


def test_adding_a_name_drops_the_cache(vocabulary_doc):
    vocabulary.vocabulary_get_exercises(clock=lambda: 0.0)
    vocabulary.vocabulary_add_exercise("Kniebeuge")
    vocabulary.vocabulary_get_exercises(clock=lambda: 0.0)

    assert vocabulary_doc.get.call_count == 2
