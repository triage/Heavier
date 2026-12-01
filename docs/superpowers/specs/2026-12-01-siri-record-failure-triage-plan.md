# Siri "Something went wrong": logging and daily triage

Status: built in this branch. The workflow is untested until it runs with real secrets
and real data (see Rollout).

## Goal

Find and fix every cause of Siri saying **"Something went wrong"** when recording a
lift with `RecordLiftIntent`, on iOS or in the cloud functions. Re-prompts for
reps/sets/weight and the parser not understanding the user are normal conversation
and out of scope.

## 1. Logging (iOS)

`RecordLiftFailureLog` + `RecordLiftStageTracker` (`Heavier/Intents/RecordLiftIntent/`).

"Something went wrong" has two sources, and both are captured:

1. **An error thrown out of `perform()`.** Logged with the stage it happened in and a
   reason code.
2. **The run being cut short:** a Siri timeout, or the process being killed or
   crashing. No `catch` runs then, so the tracker keeps the in-flight run (stage,
   elapsed time, what Siri heard) in `UserDefaults`, and the **next** invocation logs
   it as `interrupted`.

| Sink | What goes there |
|---|---|
| Crashlytics non-fatal | Only "Something went wrong" candidates: `outcome=failed` at a stage that isn't waiting on the user. Domain `RecordLiftIntent.<stage>`, code = reason. Custom keys: `heard` (Siri's input), `error_*`, `elapsed_ms`, `detail`, `attempt_id`. |
| Analytics `siri_record_failure` | All of the above, plus prompts that threw (usually a cancel), runs abandoned while Siri waited on the user, and cloud problems the intent worked around (`outcome=recovered`). |
| Analytics `Siri` / `complete` | Now carries `duration_ms`, to see how close successful runs come to Siri's timeout. |

Not logged: the user declining, `CancellationError`, re-prompts, "didn't understand".

Reason codes are Crashlytics grouping keys. Never renumber them once shipped:
1 functions_unavailable, 2 cloud_error, 3 bad_response_shape, 4 decode_error,
5 no_exercise, 6 missing_value, 7 format_failed, 8 entity_build_failed,
9 prompt_threw, 10 save_failed, 11 unexpected_error, 12 interrupted.

Known caveat: Crashlytics uploads non-fatals on the next app launch, and keeps at most 8
per launch on the device.

A suspect worth checking first: `perform()` waits for the recommendation fetch
**before** saving the lift. If that call is slow and Siri times out, the lift is lost.
This shows up as `interrupted` at stage `recommendation`.

## 2. Daily agent (GitHub Actions, Ubuntu)

`.github/workflows/siri-failure-triage.yml`, daily at 11:17 UTC, plus manual dispatch
with `dry_run`.

- Skips while a `siri-failure-triage` PR is open, so there's one fix in flight at a time.
- Runs `anthropics/claude-code-action` with the instructions in
  `API/siri_failures/PROMPT.md`:
  - **iOS data:** Crashlytics via the Firebase MCP server (`firebase-tools mcp`, with the
    workflow's Google credentials).
  - **Server data:** `gcloud logging read` on `jsonPayload.event="function_error"`
    (from `error_logging.py`), plus slow or failing calls to the functions the intent
    uses.
  - Picks the top group not already in `API/siri_failures/ledger.json`, reproduces it in
    a test, fixes it, runs the backend unit tests, and opens a **draft** PR.
- It can't build iOS on Linux. Its PRs say so, and the local skill verifies them.
- Tools are restricted to file edits, git, `gh pr`, `gcloud logging read`, pytest and
  Firebase MCP. Siri transcripts in the data are untrusted text, and the prompt says so.

Note: PRs opened with `GITHUB_TOKEN` don't trigger other workflows, so
`api-unit-tests.yml` won't run on them. The agent and the local skill run the tests
instead.

## 3. Local verification (`/siri-triage-prs` skill)

`.claude/skills/siri-triage-prs/SKILL.md`. Run on the Mac, e.g. `/loop 1h /siri-triage-prs`.

For each unverified triage PR, the skill:
- checks it out in a worktree and reviews it against `CLAUDE.md`;
- builds and runs `HeavierTests` (and the backend tests, if `API/` changed);
- fixes breakage on the PR branch (three attempts at most);
- comments `Verified at <sha>` with the results;
- labels it `siri-triage-verified` and marks it ready for review, or labels it
  `siri-triage-needs-human`.

It never merges.

## 4. Rollout

1. Build and test this branch on a Mac (it was written on Linux and hasn't been
   compiled). Ship it.
2. Give the `FIREBASE_SERVICE_ACCOUNT` service account **Firebase Crashlytics Viewer**
   and **Logs Viewer** on `heavier-9266d`.
3. Once `RecordLiftIntent.*` non-fatals show up in Crashlytics, run
   `gh workflow run siri-failure-triage.yml -f dry_run=true` and read the job summary.
4. Let the cron run, and start `/loop 1h /siri-triage-prs` locally. Merge or close each
   PR promptly: while one is open, the agent pauses.
