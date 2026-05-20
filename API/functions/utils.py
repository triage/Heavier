import re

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
