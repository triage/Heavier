"""The first cloud call of a Siri record must not pay a cold start.

Every deployed function imports the whole `main.py` graph (firebase_admin,
pydantic-ai, the Anthropic SDK, logfire). On Cloud Run that cold start took
20-35 s (median ~26 s) in production logs, so a `lift_resolve_params` call that
lands on a cold instance can outlast Siri, and the user hears
"Something went wrong". `lift_resolve_params` keeps a warm instance for that
reason; this test fails if that option is dropped.

It reads the real deploy manifest, not the decorator mock the other tests use,
so it runs in a subprocess: several test modules replace `firebase_functions`
in `sys.modules` with a MagicMock, and that replacement would leak in here.
"""
import json
import os
import subprocess
import sys

FUNCTIONS_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

_READ_MANIFEST = """
import json, sys
from firebase_functions.private.util import Sentinel
import lift_resolve_params
endpoint = lift_resolve_params.lift_resolve_params.__firebase_endpoint__
value = endpoint.minInstances
json.dump({"minInstances": None if isinstance(value, Sentinel) else value}, sys.stdout)
"""


def _manifest_min_instances():
    result = subprocess.run(
        [sys.executable, "-c", _READ_MANIFEST],
        cwd=FUNCTIONS_DIR,
        capture_output=True,
        text=True,
        check=True,
    )
    return json.loads(result.stdout.strip().splitlines()[-1])["minInstances"]


def test_lift_resolve_params_keeps_a_warm_instance():
    from shared_params import SIRI_ENTRY_MIN_INSTANCES

    assert SIRI_ENTRY_MIN_INSTANCES >= 1
    assert _manifest_min_instances() == SIRI_ENTRY_MIN_INSTANCES
