"""Unit tests for name_corrections (the `name_corrections` request field)."""
from name_corrections import Constants, NameCorrection, correction_for, parse_name_corrections, prompt_section


def test_parse_keeps_valid_entries():
    parsed = parse_name_corrections([
        {"heard": " drag  curl ", "exercise": "Leg Curl"},
        {"heard": "レッグカーブ", "exercise": "レッグカール"},
    ])
    assert parsed == [
        NameCorrection(heard="drag curl", exercise="Leg Curl"),
        NameCorrection(heard="レッグカーブ", exercise="レッグカール"),
    ]


def test_parse_drops_malformed_self_and_duplicate_entries():
    parsed = parse_name_corrections([
        "drag curl",
        {"heard": "drag curl"},
        {"heard": "", "exercise": "Leg Curl"},
        {"heard": "leg curl", "exercise": "Leg Curl"},
        {"heard": "drag curl", "exercise": "Leg Curl"},
        {"heard": "DRAG CURL", "exercise": "Something Else"},
        {"heard": "x" * (Constants.MAX_NAME_LENGTH + 1), "exercise": "Leg Curl"},
    ])
    assert parsed == [NameCorrection(heard="drag curl", exercise="Leg Curl")]


def test_parse_non_list_is_empty():
    assert parse_name_corrections(None) == []
    assert parse_name_corrections({"heard": "a", "exercise": "b"}) == []


def test_parse_caps_count():
    raw = [{"heard": f"heard {i}", "exercise": "Leg Curl"} for i in range(Constants.MAX_CORRECTIONS + 5)]
    assert len(parse_name_corrections(raw)) == Constants.MAX_CORRECTIONS


def test_correction_for_is_case_insensitive_and_exact():
    corrections = [NameCorrection(heard="Жим Лёжа", exercise="Становая тяга")]
    assert correction_for("жим  лёжа", corrections) == "Становая тяга"
    assert correction_for("жим", corrections) is None
    assert correction_for(None, corrections) is None


def test_prompt_section():
    assert prompt_section([]) == ""
    section = prompt_section([NameCorrection(heard="drag curl", exercise="Leg Curl")])
    assert '"drag curl" → "Leg Curl"' in section
