"""Structured error logging for Cloud Error Reporting and log-based alerting.

Plain `logger.error(f"... {e}")` calls lose two things that alerting depends on:

1. **The traceback.** Error Reporting groups failures by stack trace. With only
   the exception's `str()` there is nothing to group on, so every failure looks
   like an unmatched one-off and "a new error signature appeared" never fires.
2. **Queryable structure.** The message text ends up being the only thing that
   distinguishes one function's failures from another's, so a log-based metric
   has to regex the message instead of grouping on a label.

`log_exception` emits a single entry carrying both: `message` holds the full
traceback (what Error Reporting parses), and flat `function` / `error_type`
fields sit alongside it (what alerting policies group by):

    jsonPayload.event="function_error" | count by jsonPayload.function

The `@type` annotation opts the entry into Error Reporting explicitly rather
than relying on it to sniff a stack trace out of the message.
"""
from __future__ import annotations

import traceback
from typing import Any

from firebase_functions import logger

# Marks a log entry as a ReportedErrorEvent so Error Reporting ingests it
# instead of guessing from the message shape.
# https://cloud.google.com/error-reporting/docs/formatting-error-messages
REPORTED_ERROR_TYPE = (
    "type.googleapis.com/google.devtools.clouderrorreporting.v1beta1.ReportedErrorEvent"
)

# Shared `event` value across every function's error logs, so one filter
# catches all of them and `function` narrows it down.
ERROR_EVENT = "function_error"


def _format(prefix: str, exc: BaseException) -> str:
    """Prefix line followed by the standard Python traceback.

    Error Reporting parses the traceback out of the message, so the traceback
    must be present verbatim; the prefix line above it is preserved as the
    error's title.
    """
    formatted = "".join(
        traceback.format_exception(type(exc), exc, exc.__traceback__)
    ).rstrip()
    return f"{prefix}\n{formatted}"


def log_exception(
    function: str,
    exc: BaseException,
    *,
    message: str | None = None,
    severity: str = "ERROR",
    **fields: Any,
) -> None:
    """Log `exc` with its traceback and grouping labels.

    Parameters:
        function: Logical name of the function or component that failed.
            Used as the grouping label and as Error Reporting's service name,
            so keep it stable — renaming it splits an error's history in two.
        exc: The caught exception. Its traceback is included.
        message: Optional prefix line. Defaults to "<function> failed".
        severity: "ERROR" (default) reports to Error Reporting. Pass "WARNING"
            for a swallowed failure that should stay queryable but should not
            page anyone.
        **fields: Extra structured fields (job_id, uid, ...) merged into the
            entry. Keep them low-cardinality if you intend to group by them.
    """
    prefix = message or f"{function} failed"
    entry: dict[str, Any] = {
        "event": ERROR_EVENT,
        "function": function,
        "error_type": type(exc).__name__,
        "serviceContext": {"service": function},
        **fields,
    }

    if severity == "ERROR":
        # Only ERROR-severity entries are eligible for Error Reporting, so the
        # annotation would be meaningless — and potentially misleading in the
        # Logs Explorer — on a warning.
        entry["@type"] = REPORTED_ERROR_TYPE
        logger.error(_format(prefix, exc), **entry)
    else:
        logger.warn(_format(prefix, exc), **entry)
