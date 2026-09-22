"""Unit tests for feature_flags: Remote Config reads, caching, and fail-closed."""
import threading
import time
from unittest.mock import MagicMock, patch

import pytest

import feature_flags


class _Clock:
    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


def _config(jev: bool) -> MagicMock:
    config = MagicMock()
    config.get_boolean.side_effect = lambda key: jev if key == feature_flags.JEV_FLAG else False
    return config


@pytest.fixture(autouse=True)
def _fresh_cache():
    feature_flags._reset_cache()
    yield
    feature_flags._reset_cache()


def test_flag_off_when_remote_config_says_false():
    with patch.object(feature_flags, "_load_config", return_value=_config(False)):
        assert feature_flags.use_jev(clock=_Clock()) is False


def test_flag_on_when_remote_config_says_true():
    with patch.object(feature_flags, "_load_config", return_value=_config(True)):
        assert feature_flags.use_jev(clock=_Clock()) is True


def test_load_failure_reads_as_off_and_is_logged():
    with patch.object(feature_flags, "_load_config", side_effect=RuntimeError("no app")), \
            patch.object(feature_flags, "log_exception") as log:
        assert feature_flags.use_jev(clock=_Clock()) is False
    log.assert_called_once()
    assert log.call_args.kwargs["severity"] == "WARNING"


def test_unparseable_value_reads_as_off():
    config = MagicMock()
    config.get_boolean.side_effect = ValueError("not a boolean")
    with patch.object(feature_flags, "_load_config", return_value=config):
        assert feature_flags.use_jev(clock=_Clock()) is False


def test_template_is_cached_within_ttl_then_refreshed_in_background():
    clock = _Clock()
    load = MagicMock(side_effect=[_config(False), _config(True)])
    with patch.object(feature_flags, "_load_config", load):
        assert feature_flags.use_jev(clock=clock) is False

        clock.now += feature_flags.Constants.CACHE_TTL_SECONDS - 1
        assert feature_flags.use_jev(clock=clock) is False
        assert load.call_count == 1

        # Stale: the request gets the previous value while the refresh runs...
        clock.now += 1
        assert feature_flags.use_jev(clock=clock) is False
        feature_flags._wait_for_refresh()
        assert load.call_count == 2
        # ...and the next one sees the refreshed template.
        assert feature_flags.use_jev(clock=clock) is True


def test_slow_refresh_does_not_block_requests():
    clock = _Clock()
    release = threading.Event()
    calls = []

    def load():
        calls.append(1)
        if len(calls) > 1:
            release.wait(timeout=10)  # the refresh hangs
        return _config(True)

    with patch.object(feature_flags, "_load_config", load):
        assert feature_flags.use_jev(clock=clock) is True

        clock.now += feature_flags.Constants.CACHE_TTL_SECONDS
        started = time.monotonic()
        # Concurrent requests during the hung refresh are served the stale
        # value immediately, and only one refresh is started.
        for _ in range(5):
            assert feature_flags.use_jev(clock=clock) is True
        assert time.monotonic() - started < 1
        # The refresh thread may not have reached `load` yet; give it a moment.
        deadline = time.monotonic() + 1
        while len(calls) < 2 and time.monotonic() < deadline:
            time.sleep(0.01)
        assert len(calls) == 2
        release.set()


def test_first_load_waits_only_briefly_for_a_hung_fetch():
    release = threading.Event()

    def load():
        release.wait(timeout=10)
        return _config(True)

    with patch.object(feature_flags, "_load_config", load), \
            patch.object(feature_flags.Constants, "FIRST_LOAD_WAIT_SECONDS", 0.05):
        started = time.monotonic()
        assert feature_flags.use_jev(clock=_Clock()) is False
        assert time.monotonic() - started < 1
        release.set()


def test_failure_is_cached_so_an_outage_is_not_refetched_per_request():
    clock = _Clock()
    load = MagicMock(side_effect=RuntimeError("down"))
    with patch.object(feature_flags, "_load_config", load), \
            patch.object(feature_flags, "log_exception"):
        feature_flags.use_jev(clock=clock)
        feature_flags.use_jev(clock=clock)
    assert load.call_count == 1
