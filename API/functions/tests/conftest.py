"""Make the function modules importable from the tests, deterministically.

The modules under test (`history_db`, `devtools`, `vocabulary`, …) live in the
parent directory, not on the installed path. That worked by accident until now:
`python -m pytest` puts the working directory on `sys.path`, and a couple of
test modules insert the parent themselves at import time, so whichever of them
pytest happened to collect first fixed the path for everyone after it.

Both crutches are invisible until they aren't. CI runs the bare `pytest`
console script, which does *not* add the working directory, and
`test_coredata_export.py` sorts ahead of every module that does its own insert
— so it was the first to be collected and failed with
`ModuleNotFoundError: No module named 'devtools'` while passing locally.

pytest imports conftest before collecting any test module, so doing it here
makes the import path independent of both the invocation style and the
collection order.
"""
import sys
from pathlib import Path

FUNCTIONS_DIR = Path(__file__).resolve().parent.parent

if str(FUNCTIONS_DIR) not in sys.path:
    sys.path.insert(0, str(FUNCTIONS_DIR))
