"""What an error log has to carry for alerting to work.

Two consumers, one entry: Error Reporting parses the traceback out of the
message to group failures, and log-based metrics group on the flat fields.
Both are easy to break silently — the logs still look fine, the alerts just
never fire — so they are pinned here.
"""
import os
import sys
from unittest.mock import MagicMock

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from conftest import stub_firebase_params

sys.modules['firebase_functions'] = MagicMock()
# Not a MagicMock: the `SecretParam`s built against this entry are shared with
# every test that runs after this module. See `conftest.StubSecretParam`.
stub_firebase_params()

import error_logging
from error_logging import ERROR_EVENT, REPORTED_ERROR_TYPE, log_exception


def _capture(monkeypatch):
    """Record (severity, message, fields) for each entry written."""
    captured: list[tuple[str, str, dict]] = []

    class _Logger:
        def error(self, msg, **fields):
            captured.append(("ERROR", msg, fields))

        def warn(self, msg, **fields):
            captured.append(("WARNING", msg, fields))

    # Replace the whole `logger`, never its methods. `error_logging.logger` is
    # often a MagicMock shared with other test modules (whichever stubbed
    # `firebase_functions` first), and since pytest 9 undoing a
    # `monkeypatch.setattr` of an auto-created mock attribute deletes it, so
    # every later `logger.error` / `logger.warn` raised AttributeError.
    monkeypatch.setattr(error_logging, "logger", _Logger())
    return captured


def _raise_through_a_frame() -> BaseException:
    """Return an exception carrying a real traceback with a named frame."""
    def inner():
        raise ValueError("upstream refused the request")

    try:
        inner()
    except ValueError as exc:
        return exc
    raise AssertionError("unreachable")


def test_message_contains_the_traceback(monkeypatch):
    """Error Reporting groups by stack trace; without one every failure is a
    unique unmatched event and 'new error appeared' never fires."""
    captured = _capture(monkeypatch)

    log_exception("workout_summary", _raise_through_a_frame())

    _, message, _ = captured[0]
    assert "Traceback (most recent call last):" in message
    assert "in inner" in message
    assert "ValueError: upstream refused the request" in message


def test_message_keeps_the_prefix_above_the_traceback(monkeypatch):
    captured = _capture(monkeypatch)

    log_exception("workout_trends", _raise_through_a_frame(), message="custom prefix")

    _, message, _ = captured[0]
    assert message.startswith("custom prefix\n")


def test_default_prefix_names_the_function(monkeypatch):
    captured = _capture(monkeypatch)

    log_exception("workout_plan", _raise_through_a_frame())

    _, message, _ = captured[0]
    assert message.startswith("workout_plan failed\n")


def test_fields_are_flat_so_a_metric_can_group_by_function(monkeypatch):
    captured = _capture(monkeypatch)

    log_exception("exercise_goal", _raise_through_a_frame())

    _, _, fields = captured[0]
    assert fields["event"] == ERROR_EVENT
    assert fields["function"] == "exercise_goal"
    assert fields["error_type"] == "ValueError"


def test_error_severity_opts_into_error_reporting(monkeypatch):
    captured = _capture(monkeypatch)

    log_exception("workout_summary", _raise_through_a_frame())

    severity, _, fields = captured[0]
    assert severity == "ERROR"
    assert fields["@type"] == REPORTED_ERROR_TYPE
    assert fields["serviceContext"] == {"service": "workout_summary"}


def test_warning_severity_stays_out_of_error_reporting(monkeypatch):
    """A swallowed best-effort failure should stay queryable without paging."""
    captured = _capture(monkeypatch)

    log_exception(
        "history_analysis_push", _raise_through_a_frame(), severity="WARNING"
    )

    severity, message, fields = captured[0]
    assert severity == "WARNING"
    assert "@type" not in fields
    assert "Traceback (most recent call last):" in message
    assert fields["error_type"] == "ValueError"


def test_extra_fields_are_merged(monkeypatch):
    captured = _capture(monkeypatch)

    log_exception(
        "history_analysis_worker", _raise_through_a_frame(), job_id="job-123"
    )

    _, _, fields = captured[0]
    assert fields["job_id"] == "job-123"
    assert fields["function"] == "history_analysis_worker"


def test_handles_an_exception_with_no_traceback(monkeypatch):
    """Constructed-but-never-raised exceptions must not crash the logger."""
    captured = _capture(monkeypatch)

    log_exception("workout_plan", RuntimeError("never raised"))

    _, message, fields = captured[0]
    assert "RuntimeError: never raised" in message
    assert fields["error_type"] == "RuntimeError"
