"""Unit tests for siri_pool: the keys shared by collection, review, apply and serving."""
from siri_pool import contributor_key, language_key, pair_id


def test_language_key_takes_primary_subtag():
    assert language_key("en-US") == "en"
    assert language_key("zh-Hans-CN") == "zh"
    assert language_key("DE") == "de"
    assert language_key("pt_BR") == "pt"
    assert language_key("") is None
    assert language_key("   ") is None
    assert language_key(None) is None


def test_pair_id_ignores_case_and_spacing():
    assert pair_id("en", "Weighted  Tricep Tip", "weighted tricep dip") == pair_id(
        "en", "weighted tricep tip", "Weighted Tricep Dip"
    )


def test_pair_id_differs_by_language():
    assert pair_id("en", "a", "b") != pair_id("de", "a", "b")


def test_pair_id_differs_by_direction():
    assert pair_id("en", "a", "b") != pair_id("en", "b", "a")


def test_pair_id_is_sha256_hex():
    value = pair_id("ja", "レッグカール", "レッグ・カール")
    assert len(value) == 64
    int(value, 16)


def test_contributor_key_is_keyed_and_stable():
    assert contributor_key("uid1", "s") == contributor_key("uid1", "s")
    assert contributor_key("uid1", "s") != contributor_key("uid1", "t")
    assert contributor_key("uid1", "s") != contributor_key("uid2", "s")
    assert "uid1" not in contributor_key("uid1", "s")
