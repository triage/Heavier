# Daily Siri record-failure triage agent: plan

Status: proposed. The logging it depends on (step 1) ships in this branch; the
agent itself (steps 2 to 5) is not built yet.

## Goal

Once every 24 hours, an agent reads every way `RecordLiftIntent` failed over the
last day, picks the most frequent failure it can fix in code, and opens a draft
PR that fixes it. A person reviews and merges; the agent never merges.

## 1. The data (done)

`RecordLiftFailureLog` (`Heavier/Intents/RecordLiftIntent/RecordLiftFailureLog.swift`)
logs every failure exit of the intent to two places:

| Sink | Shape | Used for |
|---|---|---|
| Crashlytics non-fatal | domain `RecordLiftIntent.<stage>`, code = reason (stable ints), userInfo = all fields + underlying error | **The agent's source.** One Crashlytics issue per stage+reason, with event samples. No extra setup. |
| Analytics event `siri_record_failure` | `stage`, `reason`, `outcome`, `error_type/domain/code/description`, `attempt_id`, `detail`, `heard` (each ≤100 chars) | Rates and trends: failures per invocation (`Siri` / `action=invoke`). Needs the BigQuery export to be read by code. |

`outcome` is `failed` (no lift was recorded) or `recovered` (degraded but kept
going, e.g. `lift_resolve_params` was down and the raw message was used).

Stages: `parse`, `reprompt`, `resolve_exercise`, `resolve_name_cloud`,
`add_exercise_name`, `request_values`, `build_confirmation`, `confirm`,
`recommendation`, `save`, `result`.

Caveats:
- Crashlytics uploads non-fatals on the app's next launch, and keeps at most 8
  per launch on the device. A 24h window will lag slightly. That's fine for triage.
- `user_declined` and `prompt_threw` are mostly the user saying no or cancelling.
  The agent watches their *rate*, and only acts if it jumps.
- Data starts once a build with this logging is in users' hands.

## 2. Where the agent runs: a GitHub Actions cron (recommended)

Copy the pattern of `.github/workflows/siri-corrections-review.yml`, which already
runs a daily Claude review with `FIREBASE_SERVICE_ACCOUNT` and `ANTHROPIC_API_KEY`:

New workflow `siri-failure-triage.yml`:
1. `schedule: cron '0 11 * * *'` + `workflow_dispatch` (with `dry_run`).
2. **Skip if a `siri-failure-triage` PR is already open.** One fix in flight at a time.
3. Authenticate to Google Cloud with `FIREBASE_SERVICE_ACCOUNT`. The account needs the
   *Firebase Crashlytics Viewer* role, plus *BigQuery Data Viewer* if the Analytics
   export is used.
4. `python API/siri_failures/export.py --since 24h > failures.json`: pulls the
   `RecordLiftIntent.*` issues and their sample events, grouped by stage/reason,
   with counts, sample `error_description` / `detail` / `heard`, and app versions.
   With the BigQuery export it also reports failure rate per invocation.
5. Run `anthropics/claude-code-action` with a fixed prompt (below), on
   **`macos-latest`** so it can build and run the `HeavierTests` suite with xcodebuild.
   An Ubuntu runner can't compile the app, so its fixes would be untested.
6. The agent opens a **draft** PR labelled `siri-failure-triage`, or, if nothing is
   actionable, files only the daily summary (as a workflow job summary, or an issue it
   updates).

### Agent prompt (outline)

- Read `failures.json` and `API/siri_failures/ledger.json`. The ledger lists groups
  already fixed or ruled out, with PR links, so nothing is proposed twice.
- Rank groups by `failed` count first, then `recovered`. Skip user-behaviour reasons
  unless their rate rose more than 2× against the 7-day baseline.
- Pick **one** group that has a code-level cause. Reproduce it in a unit test in
  `OverloadTests/` (or `API/functions/tests/` for a server cause, e.g. `cloud_error`
  from `lift_resolve_params`). Fix it, run the tests, follow `CLAUDE.md`
  (internationalization, no magic numbers, services out of views, wrapped Int handling).
- Open a draft PR: the failure group, counts, sample events, root cause, fix, and test
  evidence. Add the group to the ledger in the same PR.
- Never merge, never disable tests, never change the logging codes (they're
  Crashlytics grouping keys).
- If there's no safe fix, write up the analysis and stop.

## 3. Alternative: Claude Code scheduled task

A Claude Code cloud scheduled task (fresh session per run, daily) could run the same
prompt. It needs a cloud environment with network access to the Firebase/Crashlytics
APIs, a credential for them, and the Claude GitHub App on the repo. It's simpler to
start, but it can't run xcodebuild (Linux), and its secrets live outside the repo's
existing CI setup. Use it only if the GitHub Actions route is blocked.

## 4. Rollout

1. Ship an app build with this logging. Check in the Crashlytics console that
   `RecordLiftIntent.*` non-fatals arrive.
2. Optional: turn on the Analytics → BigQuery daily export, for rates.
3. Write `export.py` with tests, and run the workflow with `dry_run=true` for a few
   days. Read its summaries.
4. Turn on the cron. Review cadence: merge or close each PR within a day, because the
   one-open-PR rule otherwise pauses the agent.

## 5. Open decisions

- macOS runner cost (≈10× Linux minutes) vs. untested iOS fixes.
- Whether server-side causes (cloud function errors) are in scope for the same
  agent, or only iOS.
- Whether `heard` (the Siri transcript) should keep going to Crashlytics. It already
  goes to Analytics in the existing `Siri`/`invoke` event.
