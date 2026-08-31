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


def test_missing_or_unknown_tags_fall_back_to_english():
    assert response_language_name("") is None
    assert response_language_name("   ") is None
    assert response_language_name(None) is None
    assert response_language_name("xx-YY") is None
