import json
import re
from typing import Any

_INT_RE = re.compile(r"^-?\d+$")
_FLOAT_RE = re.compile(r"^-?\d+\.\d+$")


def unwrap_protobuf_wrappers(obj):
    """Recursively unwrap protobuf wrapper types and coerce numeric strings."""
    if isinstance(obj, dict):
        if "@type" in obj and "value" in obj:
            return unwrap_protobuf_wrappers(obj["value"])
        return {k: unwrap_protobuf_wrappers(v) for k, v in obj.items()}
    if isinstance(obj, list):
        return [unwrap_protobuf_wrappers(v) for v in obj]
    if isinstance(obj, str):
        s = obj.strip()
        if _INT_RE.match(s):
            try:
                return int(s)
            except Exception:
                return obj
        if _FLOAT_RE.match(s):
            try:
                return float(s)
            except Exception:
                return obj
        return obj
    return obj


_LANGUAGE_SUBTAG_RE = re.compile(r"^[a-z]{2,3}$")

# Language subtag (ISO 639-1) -> the name we ask the model to write in. A bare
# subtag ("sv") is ambiguous prose to a model, and a full tag ("en-SE") is worse
# — see `response_language_name`.
_LANGUAGE_NAMES = {
    "ar": "Arabic",
    "cs": "Czech",
    "da": "Danish",
    "de": "German",
    "el": "Greek",
    "en": "English",
    "es": "Spanish",
    "fi": "Finnish",
    "fr": "French",
    "he": "Hebrew",
    "hi": "Hindi",
    "hu": "Hungarian",
    "id": "Indonesian",
    "it": "Italian",
    "ja": "Japanese",
    "ko": "Korean",
    "nb": "Norwegian",
    "nl": "Dutch",
    "nn": "Norwegian",
    "no": "Norwegian",
    "pl": "Polish",
    "pt": "Portuguese",
    "ro": "Romanian",
    "ru": "Russian",
    "sk": "Slovak",
    "sv": "Swedish",
    "th": "Thai",
    "tr": "Turkish",
    "uk": "Ukrainian",
    "vi": "Vietnamese",
    "zh": "Chinese",
}

# Tags whose region or script subtag names a genuinely distinct written variant,
# so it must survive normalization instead of collapsing to the bare language.
_LANGUAGE_VARIANT_NAMES = {
    "pt-br": "Brazilian Portuguese",
    "zh-hans": "Simplified Chinese",
    "zh-hant": "Traditional Chinese",
    "zh-cn": "Simplified Chinese",
    "zh-sg": "Simplified Chinese",
    "zh-tw": "Traditional Chinese",
    "zh-hk": "Traditional Chinese",
    "zh-mo": "Traditional Chinese",
}


def response_language_name(preferred_language) -> str | None:
    """Return the language to write a response in, or None to leave it in English.

    The device sends a full BCP-47 tag, whose region subtag says where the user
    is, not what they read. Interpolating that tag straight into the prompt
    ("Respond in en-SE") turned an English-speaking user in Sweden into a
    Swedish-speaking one: the model read the region as the language. Only the
    language subtag decides the response language here, except for the
    script/region pairs in `_LANGUAGE_VARIANT_NAMES` that really are separate
    written variants.

    Returns None for English in any region, and for anything that isn't a
    well-formed language subtag, so callers leave the prompt's own language
    alone rather than instructing the model to write in noise.

    A well-formed subtag that isn't in the name map is returned as-is ("ca" for
    "ca-ES"). The UI is localized into ten languages, every one of which is in
    the map — but the tag comes from the device, not from what the UI ships, so
    a Catalan speaker reads an English UI by iOS fallback and still sends
    "ca-ES" here. Falling back to English for every language outside the map
    would take those users off their own language to fix a bug they never had.
    """
    if not preferred_language:
        return None
    tag = str(preferred_language).strip().replace("_", "-").lower()
    if not tag:
        return None

    variant = _LANGUAGE_VARIANT_NAMES.get(tag)
    if variant:
        return variant
    # zh-Hans-CN and friends: the script subtag decides, the region doesn't.
    parts = tag.split("-")
    if len(parts) > 2:
        variant = _LANGUAGE_VARIANT_NAMES.get(f"{parts[0]}-{parts[1]}")
        if variant:
            return variant

    subtag = parts[0]
    name = _LANGUAGE_NAMES.get(subtag)
    if name == "English":
        return None
    if name:
        return name
    # ISO 639 codes are 2 or 3 letters; anything else is not a language.
    return subtag if _LANGUAGE_SUBTAG_RE.match(subtag) else None


# Most compact `json.dumps` separators: no space after "," or ":".
_PROMPT_JSON_SEPARATORS = (",", ":")


def prompt_json(value: Any) -> str:
    """Serialize data for an LLM prompt as compact, single-line JSON.

    Models read compact JSON as well as pretty-printed JSON, but `indent=2`
    spends tokens on a newline and indentation for every key, which for a
    list of lifts is a large share of the payload. Non-ASCII text (exercise
    names in any language) is kept as written rather than \\u-escaped, which
    would also cost more tokens.
    """
    return json.dumps(value, ensure_ascii=False, separators=_PROMPT_JSON_SEPARATORS)
