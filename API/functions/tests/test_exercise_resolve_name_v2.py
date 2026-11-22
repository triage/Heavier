"""Unit tests for exercise_resolve_name_v2's handling of `name_corrections`."""
from unittest.mock import MagicMock, patch

from conftest import stub_firebase_params
import sys

mock_https_fn = MagicMock()
mock_https_fn.on_call = lambda *a, **k: (lambda f: f)
sys.modules['firebase_functions'] = MagicMock(https_fn=mock_https_fn)
stub_firebase_params()

import exercise_resolve_name_v2 as v2  # noqa: E402


def _req(query, recent=None, corrections=None):
    req = MagicMock()
    req.data = {"query": query, "recent_exercises": recent or []}
    if corrections is not None:
        req.data["name_corrections"] = corrections
    return req


def test_exact_heard_name_resolves_without_llm():
    with patch.object(v2, "llm_resolve_exercise_name") as llm, \
            patch.object(v2, "vocabulary_get_exercises", return_value=[]):
        result = v2.exercise_resolve_name_v2(_req(
            "drag curl", ["Squat"], [{"heard": "drag curl", "exercise": "Leg Curl"}],
        ))
    assert result == {"name": "Leg Curl", "name_original": "drag curl", "matched": True, "source": "user_correction"}
    llm.assert_not_called()


def test_corrections_alone_reach_the_llm():
    with patch.object(v2, "llm_resolve_exercise_name", return_value="Leg Curl") as llm, \
            patch.object(v2, "vocabulary_get_exercises", return_value=[]):
        result = v2.exercise_resolve_name_v2(_req(
            "drag curls", [], [{"heard": "drag curl", "exercise": "Leg Curl"}],
        ))
    assert result["name"] == "Leg Curl"
    assert result["source"] == "llm"
    corrections = llm.call_args.args[3]
    assert [(c.heard, c.exercise) for c in corrections] == [("drag curl", "Leg Curl")]


def test_llm_may_answer_with_a_correction_target():
    class _Result:
        class output:
            matched_name = "leg curl"
        usage = None

    agent = MagicMock()
    agent.run_sync.return_value = _Result()
    with patch.object(v2, "_AGENT", return_value=agent), patch.object(v2, "track"):
        resolved = v2.llm_resolve_exercise_name(
            "drag curls", ["Squat"], "", [v2.NameCorrection(heard="drag curl", exercise="Leg Curl")],
        )
    assert resolved == "Leg Curl"
    prompt = agent.run_sync.call_args.args[0]
    assert '"drag curl" → "Leg Curl"' in prompt
