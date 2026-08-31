# Normalization of the BCP-47 tag the app sends into the language the model
# should answer in.
from utils import response_language_name


def test_english_in_a_non_english_region_stays_english():
    # The bug: "en-SE" was interpolated verbatim, and the model read the region
    # as the language and answered an English speaker in Sweden in Swedish.
    assert response_language_name("en-SE") is None


def test_plain_english_stays_english():
    assert response_language_name("en") is None
    assert response_language_name("en-US") is None
    assert response_language_name("en_GB") is None


def test_non_english_tag_maps_to_a_language_name():
    assert response_language_name("sv-SE") == "Swedish"
    assert response_language_name("de-DE") == "German"
    assert response_language_name("fr") == "French"


def test_distinct_written_variants_survive_normalization():
    assert response_language_name("pt-BR") == "Brazilian Portuguese"
    assert response_language_name("pt-PT") == "Portuguese"
    assert response_language_name("zh-Hans-CN") == "Simplified Chinese"
    assert response_language_name("zh-TW") == "Traditional Chinese"


def test_english_in_every_region_stays_english():
    for tag in ("en-GB", "en-IN", "en-DE", "en-JP", "en-419", "en-Latn-SE"):
        assert response_language_name(tag) is None, tag


def test_non_english_language_survives_an_english_speaking_region():
    # The inverse case: a Swedish speaker living in the US still wants Swedish.
    assert response_language_name("sv-US") == "Swedish"


def test_language_outside_the_name_map_keeps_its_subtag():
    # Not in _LANGUAGE_NAMES, but still a language the user reads — falling back
    # to English here would be the region bug in reverse.
    assert response_language_name("ca-ES") == "ca"
    assert response_language_name("et-EE") == "et"


def test_missing_or_malformed_tags_fall_back_to_english():
    assert response_language_name("") is None
    assert response_language_name("   ") is None
    assert response_language_name(None) is None
    assert response_language_name("123") is None
