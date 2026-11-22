# Siri Name Corrections: Daily Review PR — Design

Status: approved · 2026-11-22

## Why

When Siri mishears an exercise name ("weighted tricep tip" for "weighted tricep dip"), the user retries until
it works. Each device already learns from this: after a confirmed recording, `exercise_name_correction_check`
judges which failed attempts were mishearings, and the app stores them as personal corrections.

The goal here is to let a correction one person taught help everyone who has that exercise, with a human
approving every pair before it reaches anyone else. Today there is effectively one Siri user (the owner), so
the first job of this system is to let the owner see, test and tune what it proposes.

This replaces the automatic `collecting → trusted` promotion in `docs/siri-mishearing-pooling-plan.md` with
human approval through a pull request. The rest of that plan (per-language pairs, hashed contributors,
"personal beats pooled", "never hijack a real exercise") still applies.

## Goals

- Collect judged mishearing pairs on the server, per language.
- Once a day, propose new pairs in a PR the owner can read in a minute and approve by merging.
- On merge, make approved pairs live for every user who has the target exercise, with no deploy.
- Keep the minimum number of distinct users per pair and the run frequency adjustable without code changes
  beyond a config value and a cron line.

## Non-goals (v1)

- A rejection endpoint that counts users rejecting a pooled correction. Blocking is done by a PR or by hand in
  Firestore. Can come later.
- Detecting mishearings the device missed (raw attempt logging). The source is judged pairs only.
- Syncing personal corrections across a user's devices.
- App Check / abuse protection beyond the human review. Revisit before there are many users.

## Anti-goals

- A pair reaching another user without a merged PR.
- The LLM having write access to Firestore or the repo beyond the PR it is given.
- Each approval triggering a functions deploy.
- Matching English words in code, or assuming a language or unit from the locale (see CLAUDE.md).

## Approaches considered

| Approach | Trade-off | Decision |
|---|---|---|
| **A. Script + one Claude call** in a scheduled GitHub Actions workflow | Predictable, cheap, testable with fixed data. A crafted transcript can at most flip keep/drop on a pair the reviewer sees. | **Chosen** |
| B. Claude Code agent via the GitHub Action | Flexible (could inspect vocabulary, past PRs), but nondeterministic, costlier, harder to test, and reads user text while able to run commands. | Rejected for v1; can replace A's middle step later. |
| C. Scheduled Claude Code cloud session | Schedule editable in a UI, but runs outside the repo's GitHub secrets, so Firestore credentials would live somewhere new. | Rejected |

Storage of approved pairs: a JSON batch file in the repo is the approval record; a GitHub Action writes it to
Firestore on merge. Rejected alternative: a JSON file bundled into `API/functions` and read at startup. That
redeploys every function per batch and loads every pair into every function's memory, and these functions are
already near their memory limit (see `vocabulary.py`).

## Decided by the owner

- Approval is a merged PR; merge writes to Firestore via a GitHub Action.
- The review reads **judged pairs**, not raw attempt sequences.
- Single-user pairs are allowed. `min_users` is a setting, starting at **1**.
- The review runs **daily** for now; cadence will be reduced later.
- Approach **A**.
- Delivered as two PRs: backend and iOS (see Delivery).
- Runs daily at 10:00 UTC, with manual runs and a dry-run mode for testing.

## Design

### Flow

```
device: confirmed recording
  └─ exercise_name_correction_check  (judges attempts, as today)
       └─ if pool=true and authenticated: record judged-yes pairs → Firestore (status: pending)

GitHub Actions, daily (siri-corrections-review.yml)
  1. skip if a PR labelled `siri-corrections` is open
  2. export pending pairs (read-only), filter by min_users + vocabulary
  3. one Claude call: keep / drop + reason per pair
  4. write API/siri_corrections/batches/YYYY-MM-DD-HHMM.json, open PR

owner: reads PR, deletes any `approve` entries they disagree with, merges

GitHub Actions, on push to main (siri-corrections-apply.yml)
  └─ approve → status trusted;  considered − approve → status rejected

later Siri request: lift_resolve_params / exercise_resolve_name_v2
  └─ trusted pairs for the language, filtered to the user's exercises, added below personal corrections
```

### 1. Collection (`exercise_name_correction_check`)

- New optional request fields: `preferredLanguage` (string) and `pool` (bool). The app already sends
  `preferredLanguage` to the other Siri functions.
- Record only when `pool` is true **and** the request is authenticated (`req.auth.uid`). Otherwise behave
  exactly as today.
- Record only attempts judged `is_mishearing = true`. Attempts ruled out in code are never recorded.
- Language key = the primary language subtag of `preferredLanguage`, lowercased (`en-US` → `en`,
  `zh-Hans-CN` → `zh`). Missing or empty → don't record. *(my call: Siri's recognition differs little across
  regions of one language, and a finer key would split one user's own pairs.)*
- `preferredLanguage` is the app's language (`Locale.preferredLanguages.first`), a stand-in for Siri's
  recognition language, which apps can't read directly. *(my call: they match for nearly all users, and with
  one user today a wrong key is cheap to clean up by hand.)*
- Recording failures are logged with `log_exception` and never fail the request.

**Firestore:** `siri_mishearings/{lang}/pairs/{pairId}`

| Field | Meaning |
|---|---|
| `heard`, `exercise` | Whitespace-collapsed names as sent (case preserved for display) |
| `status` | `pending` · `trusted` · `rejected` · `blocked` |
| `users` | Distinct contributors |
| `confirmations` | Total confirmations |
| `lastScore` | Latest Jev probability, or null when the Haiku fallback judged it |
| `firstSeen`, `lastSeen` | Timestamps |
| `reviewedBatch` | Batch file name that set `trusted` / `rejected` |

- `pairId` = SHA-256 of `lang + "\n" + casefold(heard) + "\n" + casefold(exercise)`, hex.
- `contributors/{HMAC-SHA256(secret, uid)}` subcollection with `firstSeen`; Firestore TTL ~180 days. The raw
  uid is never stored. Secret: a new Firebase secret (e.g. `SIRI_POOL_HMAC_KEY`).
- One transaction per pair: create the contributor doc if absent (then `users += 1`), always
  `confirmations += 1`, update `lastSeen` / `lastScore`. A new pair starts `pending`. A pair already `trusted`,
  `rejected` or `blocked` keeps its status; its counts still update.
- Firestore rules: server-only access to `siri_mishearings`.

### 2. Daily review (`siri-corrections-review.yml` + `review.py`)

- Triggers: `schedule` daily at **10:00 UTC** (`0 10 * * *`), and `workflow_dispatch` for manual runs
  (Actions tab → Run workflow, or `gh workflow run siri-corrections-review.yml`). Changing cadence = editing
  the cron line.
- **Dry run:** `review.py --dry-run` does everything except open a PR: it prints the batch JSON and the PR body
  to stdout. The workflow's `workflow_dispatch` has a `dry_run` boolean input that passes it through, and the
  script runs locally with Application Default Credentials (`gcloud auth application-default login`) and
  `ANTHROPIC_API_KEY` in the environment. A dry run ignores the open-PR check, so it can be run any time.
- Config in `API/siri_corrections/config.json`:
  - `min_users` (start 1)
  - `max_pairs_per_batch` (start 50) — keeps the PR readable and the Claude call bounded
  - `model` — the Claude model id for the review call
- If a PR with label `siri-corrections` is open, exit. One open batch at a time means nothing is proposed twice;
  pending pairs wait for the next run. Closing a PR without merging leaves its pairs `pending`, so they are
  proposed again; to reject them permanently, merge with them removed from `approve`.
- Export: all `pending` pairs across languages with `users >= min_users` that pass the code filters, oldest
  `firstSeen` first, up to `max_pairs_per_batch`. The review script only reads Firestore.
- Code filters before the LLM. A pair that fails one is **left out of the batch and stays `pending`**, so it
  can be proposed later (for example once its exercise joins the vocabulary). *(my call: only pairs the
  reviewer actually saw should ever become `rejected`.)*
  - `exercise` not in the shared vocabulary (`vocabulary_get_exercises()`, case-insensitive)
  - `heard` equals `exercise` case-insensitively
- One Claude call over the remaining pairs, structured output: for each `pairId`, `keep: bool` and a one-line
  `reason`. The prompt says names can be in any language or script, must not be translated, and gives
  examples in several languages. It asks: is `heard` plausibly how speech recognition in that language would
  mishear `exercise`, and would mapping it risk hijacking a different real exercise? Pair text is passed as
  data (JSON), not instructions. Any `pairId` missing from the answer counts as dropped.
- If nothing survives the filters, no batch and no PR.
- Batch file `API/siri_corrections/batches/YYYY-MM-DD-HHMM.json` (UTC, so a second run the same day gets its own
  file and branch; an existing batch file is never overwritten):

```json
{
  "batch": "2026-11-22-1000",
  "min_users": 1,
  "model": "<model id>",
  "considered": [{"pairId": "<pairId>", "lang": "en"}, "..."],
  "approve": [
    {"pairId": "…", "lang": "en", "heard": "weighted tricep tip", "exercise": "Weighted Tricep Dip",
     "users": 1, "confirmations": 3, "lastScore": 0.91, "reason": "t/d confusion, same exercise otherwise"}
  ],
  "dropped": [
    {"pairId": "…", "lang": "de", "heard": "…", "exercise": "…", "users": 1, "reason": "different muscle group"}
  ]
}
```

- `considered` = every pair in `approve` plus every pair in `dropped` (the LLM's drops), each with its
  language, so a pair whose `approve` entry the reviewer deleted can still be found and rejected.
  Code-filtered pairs are never in a batch.
- PR: branch `siri-corrections/YYYY-MM-DD-HHMM`, label `siri-corrections`, body = a table of `approve` and a table of
  `dropped`, plus instructions: delete `approve` entries you disagree with; move a `dropped` entry into `approve`
  to overrule the model; on merge, everything left in `dropped` is rejected.
  Opened with `GITHUB_TOKEN` (`contents: write`, `pull-requests: write`; the repo setting allowing Actions to
  create PRs must be on). PRs opened by `GITHUB_TOKEN` don't trigger other workflows; that's fine for a
  data-only PR.
- Secrets: existing `FIREBASE_SERVICE_ACCOUNT` and `ANTHROPIC_API_KEY`. That service account is the deploy
  account and can write; the LLM call has no tools, so it can't use it. *(my call: reuse it for v1; a dedicated
  read-only account for review is a later hardening step.)*

### 3. Apply on merge (`siri-corrections-apply.yml` + `apply.py`)

- Trigger: push to `main` touching `API/siri_corrections/batches/**`, plus `workflow_dispatch` with a batch name.
- For each changed batch file: every `approve` pair → `trusted`; every `considered` pair not in `approve` →
  `rejected`; set `reviewedBatch`. Upsert, so re-running is harmless. A pair approved by hand that doesn't exist
  in Firestore yet is created as `trusted` with `users` 0.
- Validates the file (schema, `pairId` matches `lang`/`heard`/`exercise`) and fails the run loudly on mismatch,
  writing nothing.
- `blocked` is never overwritten by apply. Blocking/unblocking is by hand in Firestore for v1.

### 4. Serving (`lift_resolve_params`, `exercise_resolve_name_v2`)

- Loader: trusted pairs for a language, cached per instance with a TTL (start 10 minutes; a merge reaches all
  instances within that). Same non-blocking refresh pattern as `feature_flags.py`. Failure → no pooled pairs.
- Per request, keep only pairs where:
  - `exercise` is in the request's `recent_exercises` (case-insensitive) — the user has it;
  - `heard` is **not** in `recent_exercises` — never hijack a real exercise;
  - the user has no personal correction for that `heard`.
- Pooled pairs are applied by **exact match only** and never go into an LLM prompt. In `lift_resolve_params`
  the exact match is on the extracted exercise name; in `exercise_resolve_name_v2` on the query. Personal
  corrections are checked first. *(my call: when a pair reaches the model, the server can't tell whether the
  model applied it or the user simply said their exercise correctly. Today's code labels any output equal to a
  correction target as `user_correction`, which for pooled pairs would mislabel plain requests for the user's
  common exercises.)*
- Pooled pairs are only served to apps that send `pooled_suppressed` (an empty list counts). Apps already
  installed don't send it and can't confirm or reject a pooled match, so they never get one.
- A pooled match reports source `pooled_correction` and adds `pooledCorrection: {"heard", "exercise"}` to the
  response, so the app knows which pair to save or suppress.
- Gated by a server Remote Config flag (`siri_pool_use`, default off) so serving can be turned off without a
  deploy.

### 5. iOS

- Settings toggle "Help improve Siri recognition", default **off**. *(my call: opt-in is the safe default; the
  owner turns it on.)* Sent as `pool` on `exercise_name_correction_check`, with `preferredLanguage`.
- Make sure the check call is authenticated: sign in anonymously first if there is no current user, as
  `AnalysisBackend.authenticatedUid()` does.
- Treat `pooled_correction` like `user_correction` everywhere the app checks the source (e.g. the token-gate
  bypass in `RecordLiftIntent+ResolveExercise.swift`). On confirm, save `pooledCorrection` as a personal
  `ExerciseNameCorrection`. On reject, store a local suppression for that `heard` → `exercise` and send
  suppressed pairs so the server skips them (or filter on device; builder's choice).
- User-facing strings go through the string catalog.

### 6. Privacy

- Stored per pair: two names, language, counts, timestamps, score. No uid, device id, lifts or weights.
- PRs contain heard text and counts only; the repo is private.
- Privacy policy needs a line about contributing Siri mishearings when the toggle is on. Must ship before the
  toggle is shown to anyone but the owner.

## Delivery: two PRs

Decided by the owner: exactly two pull requests, one per side.

1. **Backend PR** — everything under `API/`, `.github/workflows/` and Firestore config: collection in
   `exercise_name_correction_check`, Firestore rules and TTL, the review and apply scripts and workflows,
   `API/siri_corrections/config.json`, serving in both resolvers behind `siri_pool_use`, and their tests.
   Every new request field is optional, so the current app keeps working unchanged. Merge this first.
2. **iOS PR** — the Settings toggle, sending `pool` and `preferredLanguage` on the check, anonymous sign-in
   before the check, `pooled_correction` / `pooledCorrection` handling (save on confirm, suppress on reject),
   string-catalog entries and Swift tests. Depends on the backend PR being deployed.

Each PR goes on its own branch from `main`. This design doc goes in the backend PR.

## Testing

- Unit: pairId/language normalization; collection transaction (distinct users, repeat confirmations, status
  preserved); review filters and batch file shape with a fake Claude client; apply (trusted/rejected, blocked
  untouched, idempotent, schema failure writes nothing); serving filter (recent_exercises, no hijack, personal
  wins, cap).
- Integration (real model): the review call on pairs in English, Spanish, German, Japanese and Russian,
  including a pair that should be dropped (different exercise).
- iOS: Swift Testing for the source handling and suppression.
- Manual: there is only one Firebase project (`heavier-9266d`), so the end-to-end test runs in production.
  It's safe because only the owner has `pool` on and serving stays off (`siri_pool_use`) until the owner flips
  it. Steps: record a few mishearings, `workflow_dispatch` the review, merge, confirm the apply, turn on serving,
  check Siri resolves the heard name. Use `--dry-run` (locally or via the workflow input) to tune the prompt and
  `config.json` without opening PRs.

## Left to the builder

- File and module names beyond those given; how the review script shares `vocabulary.py` without living in
  `API/functions` (import path or a copy of the one function).
- The exact review prompt and model id (a current Sonnet-class model is the expectation).
