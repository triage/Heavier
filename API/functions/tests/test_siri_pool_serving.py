"""Unit tests for siri_pool_serving: which trusted pooled pairs a request may use."""
from unittest.mock import patch

import pytest

import siri_pool_serving as serving
from name_corrections import NameCorrection
from siri_pool_serving import parse_suppressed, pooled_corrections_for, pooled_match

TIP = NameCorrection(heard="weighted tricep tip", exercise="Weighted Tricep Dip")


def keep(pairs, recent, personal=(), suppressed=()):
    return pooled_corrections_for(list(pairs), recent_exercises=list(recent), personal=list(personal),
                                  suppressed=list(suppressed))


def test_keeps_pair_for_users_exercise():
    assert keep([TIP], ["weighted tricep dip"]) == [TIP]


def test_drops_pair_user_lacks():
    assert keep([TIP], ["Bench Press"]) == []


def test_never_hijacks_real_exercise():
    # Review Focus 4: the user really logs "Drag Curl".
    pairs = [NameCorrection(heard="Drag Curl", exercise="Leg Curl")]
    assert keep(pairs, ["Leg Curl", "drag curl"]) == []


def test_personal_wins():
    personal = [NameCorrection(heard="Weighted Tricep TIP", exercise="Tricep Pushdown")]
    assert keep([TIP], ["Weighted Tricep Dip"], personal=personal) == []


def test_suppressed_dropped():
    assert keep([TIP], ["Weighted Tricep Dip"], suppressed=["Weighted  tricep tip"]) == []


def test_ambiguous_heard_dropped():
    other = NameCorrection(heard="weighted tricep tip", exercise="Weighted Tricep Press")
    assert keep([TIP, other], ["Weighted Tricep Dip", "Weighted Tricep Press"]) == []


def test_ambiguity_only_counts_users_exercises():
    other = NameCorrection(heard="weighted tricep tip", exercise="Weighted Tricep Press")
    assert keep([TIP, other], ["Weighted Tricep Dip"]) == [TIP]


@pytest.fixture
def pool_on():
    with patch.object(serving, "is_enabled", return_value=True), \
            patch.object(serving, "trusted_pairs", return_value=[TIP]) as pairs:
        yield pairs


def test_pooled_match_by_exact_heard_name(pool_on):
    match = pooled_match("Weighted Tricep Tip", lang="en", recent_exercises=["Weighted Tricep Dip"],
                         personal=[], suppressed=[])
    assert match == TIP
    pool_on.assert_called_once_with("en")


def test_pooled_match_none_for_other_names(pool_on):
    assert pooled_match("bench press", lang="en", recent_exercises=["Weighted Tricep Dip"],
                        personal=[], suppressed=[]) is None


def test_pooled_match_needs_language(pool_on):
    assert pooled_match("weighted tricep tip", lang=None, recent_exercises=["Weighted Tricep Dip"],
                        personal=[], suppressed=[]) is None
    pool_on.assert_not_called()


def test_flag_off_no_match():
    with patch.object(serving, "is_enabled", return_value=False), \
            patch.object(serving, "trusted_pairs") as pairs:
        assert pooled_match("weighted tricep tip", lang="en", recent_exercises=["Weighted Tricep Dip"],
                            personal=[], suppressed=[]) is None
    pairs.assert_not_called()


def test_parse_suppressed_cleans_and_caps():
    raw = ["  a  b ", "", 3, None] + [f"n{i}" for i in range(100)]
    parsed = parse_suppressed(raw)
    assert parsed[0] == "a b"
    assert len(parsed) == serving.Constants.MAX_SUPPRESSED
    assert parse_suppressed("nope") == []


# --- trusted_pairs cache -----------------------------------------------------


@pytest.fixture(autouse=True)
def _clear_cache():
    serving._reset_cache()
    yield
    serving._reset_cache()


def test_trusted_pairs_cached_until_ttl():
    clock = [0.0]
    with patch.object(serving, "_load_trusted", return_value=[TIP]) as load:
        assert serving.trusted_pairs("en", clock=lambda: clock[0]) == [TIP]
        clock[0] = serving.Constants.CACHE_TTL_SECONDS - 1
        serving.trusted_pairs("en", clock=lambda: clock[0])
        assert load.call_count == 1
        clock[0] = serving.Constants.CACHE_TTL_SECONDS + 1
        serving.trusted_pairs("en", clock=lambda: clock[0])
        assert load.call_count == 2


def test_trusted_pairs_failure_keeps_last_good_value():
    clock = [0.0]
    with patch.object(serving, "_load_trusted", return_value=[TIP]):
        serving.trusted_pairs("en", clock=lambda: clock[0])
    clock[0] = serving.Constants.CACHE_TTL_SECONDS + 1
    with patch.object(serving, "_load_trusted", side_effect=RuntimeError("down")), \
            patch.object(serving, "log_exception"):
        assert serving.trusted_pairs("en", clock=lambda: clock[0]) == [TIP]


def test_trusted_pairs_failure_without_cache_is_empty():
    with patch.object(serving, "_load_trusted", side_effect=RuntimeError("down")), \
            patch.object(serving, "log_exception") as log:
        assert serving.trusted_pairs("en", clock=lambda: 0.0) == []
    log.assert_called_once()


def test_client_supports_pooled_only_with_list_field():
    assert serving.client_supports_pooled({"pooled_suppressed": []})
    assert not serving.client_supports_pooled({})
    assert not serving.client_supports_pooled({"pooled_suppressed": "x"})
    assert not serving.client_supports_pooled(None)
