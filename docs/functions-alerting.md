# Alerting on Cloud Functions errors

Project `heavier-9266d`. Functions are Gen2, so each one is its own Cloud Run
service and appears under `resource.type="cloud_run_revision"` with the
function name as `resource.labels.service_name`.

Two log streams carry everything below, both emitted by the functions
themselves:

| Stream | Emitted by | Severity | What it is |
| --- | --- | --- | --- |
| `jsonPayload.event="function_error"` | `error_logging.log_exception` | ERROR / WARNING | A failure, with its traceback |
| `jsonPayload.event="llm_call"` | `usage_logger.track` | INFO | One entry per model call, success or failure |

Fields are passed to the Firebase logger as keyword arguments, so they land at
the top level of the entry and are queryable as `jsonPayload.<field>`. Putting
them in the message as a JSON string instead would nest them in an opaque
`jsonPayload.message` blob — Cloud Logging does not re-parse JSON inside a
message — and every query below would silently match nothing.

## Error Reporting

`log_exception` writes the full traceback into `message` and tags the entry
with the `ReportedErrorEvent` `@type`, so Error Reporting ingests it and groups
failures by stack trace. `serviceContext.service` is set to the function name.

Turn on **Error Reporting → notifications** to get mailed the first time a new
error signature appears. That is the alert that catches a regression before any
volume threshold is crossed.

WARNING-severity entries (best-effort paths — push delivery, payload cleanup,
progress writes) deliberately carry no `@type`: they stay queryable but do not
page anyone.

## Useful queries

Everything failing, most recent first:

```
resource.type="cloud_run_revision"
jsonPayload.event="function_error"
severity>=ERROR
```

One function's failures, by kind:

```
jsonPayload.event="function_error"
jsonPayload.function="workout_summary"
jsonPayload.error_type="TimeoutError"
```

Model-call error rate — the signal that separates "Anthropic is degraded" from
"our code is broken", since it counts only the calls that reached the provider:

```
jsonPayload.event="llm_call" jsonPayload.ok=false
```

Spend per function over a window:

```
jsonPayload.event="llm_call" | sum(jsonPayload.cost_usd) by jsonPayload.function
```

## Suggested alerting policies

Create these as log-based metrics (Logging → Log-based Metrics → Create
counter metric), then attach an alerting policy with a notification channel.

1. **Error spike.** Counter on `jsonPayload.event="function_error" severity>=ERROR`,
   label `function` from `jsonPayload.function`. Alert on rate > 5 per 5 min,
   grouped by `function`. Rate rather than any-occurrence — a single client
   sending malformed data should not page anyone.
2. **Model failures.** Counter on `jsonPayload.event="llm_call" jsonPayload.ok=false`,
   labels `function` and `error_type`. Alert on rate > 3 per 5 min.
3. **Cost.** Distribution metric on `jsonPayload.cost_usd` where
   `jsonPayload.event="llm_call"`. Alert on an hourly sum above whatever a
   normal day looks like — a retry loop shows up here long before users notice.

Note that `INVALID_ARGUMENT` raises return 4xx, so an HTTP-level 5xx policy on
`run.googleapis.com/request_count` correctly ignores clients sending junk and
complements the log-based metrics above.
