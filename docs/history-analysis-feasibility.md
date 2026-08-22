# Long-Look-Back History Analysis — Feasibility & Plan

## Context

Heavier logs every set a user performs, but users still under-train muscle groups, plateau, and
drift from their split without noticing. The existing `WorkoutTrends` feature can't catch this:
it looks back **14 days** (`WorkoutTrendsService.Constants.lookbackDays = 14`), so a 31-week
incline-press plateau or a "push only 1x/week for the last year" pattern is structurally invisible to it.

We want a **new, separate feature** that reasons over the user's *entire* logged history and produces
a coached analysis with supporting evidence:

> "You're steadily progressing on pulling movements, but your pushing movements are lagging, as is core.
> This is evidenced in your incline pressing hitting plateaus. I see you're only logging push movements
> 1x/week on average. Let's examine your training split."

This document answers the feasibility question first, then plans the recommended build.
**`WorkoutTrends` is out of scope and is not modified.**

---

## Part 1 — Feasibility verdict

### The binding constraint

Every candidate design lives or dies on one number: how many tokens the user's history occupies.
Measured against the payload shape the app already builds in
`WorkoutTrendsService.loadLiftPayload()` (`{timestamp, weight, reps, sets, exercise, units}`),
assuming ~4 sessions/week × ~8 `Lift` rows per session:

| History | `Lift` rows | Pretty JSON | Compact JSON | CSV |
|---|---:|---:|---:|---:|
| 2 weeks (today's `WorkoutTrends` payload) | 64 | 2,670 | 1,774 | 656 |
| 6 months | 830 | 34,584 | 22,979 | 8,472 |
| 1 year | 1,660 | 69,104 | 45,898 | 16,878 |
| 3 years | 4,980 | **207,549** | 137,918 | 50,888 |
| 5 years | 8,300 | 346,177 | 230,111 | 85,093 |

*(~3.4 chars/token heuristic; verify with `messages.count_tokens` before committing to a budget.)*

Against the available context windows:

| Runtime | Context | 3-year history raw | Verdict |
|---|---:|---|---|
| On-device `SystemLanguageModel`, iOS 26.0–26.3 | 4,096 | **51× over** | Impossible |
| On-device `SystemLanguageModel`, iOS 26.4+ / 27 | 8,192 | **25× over** | Impossible |
| Private Cloud Compute | 32,768 | **6.3× over** | Impossible |
| Claude Opus 5 / Fable 5 | 1,000,000 | fits (21%) | Possible — but see below |

The on-device window is not "tight," it is off by one and a half orders of magnitude. Even **six
months** of history is 4.2× the on-device window. No prompt trimming closes that gap.

### The more important finding: raw-dumping is the *worst* option even where it fits

Every factual claim in the target output is a **deterministic statistic**, not a language task:

| Claim in the example | What it actually is |
|---|---|
| "only logging push 1x/week on average" | count distinct days with a `push` lift ÷ weeks |
| "incline pressing hitting plateaus" | best-set series flat over an N-week window |
| "steadily progressing on pulling" | est-1RM slope by `movementType` |
| "core is lagging" | same stat, compared across types |

A model asked to derive "1.0 sessions/week" by counting across 5,000 JSON objects will produce a
plausible number, not the correct one — and the whole value proposition here is *supporting evidence*.
So raw-dumping costs the most (~$2.17/analysis on Fable 5 for a 3-year user, scaling to $3.56 at 5
years) and buys the least reliability.

### The answer: the agentic/tool design is the right one

Running Claude on the backend and letting it query slices of the data as it sees fit is the correct
architecture, and it dissolves the context problem rather than fighting it.

The key insight is that **data crossing the wire is not data entering the context window.** The full
3-year history is ~700 KB of compact JSON (~70 KB gzipped — this data compresses ~10× on repeated
exercise names and dates). Loaded server-side into an in-memory SQLite database, the model never sees
a single raw row. It sees only tool *results*: a few hundred tokens each, exact, computed by code.

Three compounding wins:

1. **Accuracy.** Every number in the report is computed by Python/SQL, not estimated by a model.
2. **Cost decoupled from history length.** A 10-year user costs the same as a 1-year user, because
   the agent pulls only what it needs.
3. **Real investigation.** The agent can follow its nose the way the example output implies:
   notice push volume is flat → pull the push-exercise list → find incline press plateaued 31 weeks →
   check push session frequency → conclude the split is the root cause. That multi-hop chain is
   exactly what a single-shot prompt over a static blob cannot do.

**Estimated cost per analysis** (~12–14 tool calls, with prompt caching on the static system+tools prefix):

| Model | Agentic (recommended) | Raw dump, 3-year history |
|---|---:|---:|
| Sonnet 5 | ~$0.14 | ~$0.72 |
| **Opus 5** | **~$0.23** | ~$1.14 |
| Fable 5 | ~$0.45 | ~$2.17 |

### On "with MCP" — the honest answer

Letting the agent "make calls to get slices of data" is **tool use**. MCP is one *transport* for tool
use, not the capability itself.

- **In-process tools** — plain Python functions in the same Firebase worker, registered via
  `pydantic-ai`'s `@agent.tool` (already a dependency). Lowest latency, unit-testable with the existing
  `API/functions/tests/` pytest setup, no extra service. **This is the recommendation.**
- **MCP connector** (`mcp_servers` + `mcp_toolset` on the Claude API) would mean Anthropic's servers
  calling out to a *public, authenticated* Heavier endpoint holding user lift data. Extra network hop,
  new public attack surface, data-residency change — no capability gain here.
- **When MCP would earn its place:** if the same query surface should later be reachable from Claude
  Desktop/Claude Code for the team's own analytics, or if tools move to a separate service. Mitigation:
  write the tool functions as plain, typed, side-effect-free Python now; wrapping them in an MCP server
  later is a thin adapter, not a rewrite.

### On-device Foundation Models — verdict for *this* feature

**Not viable, and not close.** Beyond the 25× context gap:

- **Availability.** Requires iOS 26+ *and* Apple Intelligence hardware (iPhone 15 Pro or newer) *and*
  the user having it enabled. Heavier targets **iOS 18.0** (`IPHONEOS_DEPLOYMENT_TARGET = 18.0`, all 8
  targets). The codebase has exactly one iOS 26 gate today, and it is cosmetic
  (`.glassEffect` in `ExerciseView.swift:265`).
- **Capability.** ~3B parameters, no reasoning mode. It can narrate facts handed to it; it cannot plan
  a multi-step investigation and prioritize findings.
- **Tool calling exists on-device**, so the same tool surface is *technically* wireable — but each tool
  result consumes the same 8,192-token budget, leaving room for roughly 5–8 calls total.
- **It also can't survive backgrounding** any better than a network call — and unlike the job design
  below, there's no server to keep working while the app is suspended.

**Private Cloud Compute** (32K context, three reasoning levels, no token cost to the developer) is the
one interesting future path — 32K fits ~25–40 tool results. Blockers today: iOS 27 beta only, requires
application and approval from Apple, daily per-user quota, apps <2M downloads. Revisit after iOS 27.
Because Apple's `LanguageModel` protocol is now open (Anthropic ships `ClaudeForFoundationModels`,
conforming Claude to the same `LanguageModelSession` API), a future client-side implementation could
swap between PCC and Claude by changing one `model:` argument — v2 conversation, not this build.

---

## Part 2 — Architecture: a job, not a request

A 12–14 turn agent run takes ~45–110s. **iOS gives a backgrounded app roughly 30 seconds** before
suspending it, and `URLSession` streaming tasks on a default session die with it. A synchronous
SSE request is therefore the wrong shape: the user kicks off an analysis, switches apps, and loses it.

So the work becomes a **job**: submit → server works independently → client observes state.

```
iOS  mints jobId (UUIDv4), persists it locally, THEN submits
     ── submit {jobId, gzipped history ~70 KB} ──▶  history_analysis_submit   [HTTP fn, fast]
                                                 │ writes blob → Cloud Storage
                                                 │ CREATEs users/{uid}/analyses/{jobId}  {status: queued}
                                                 │ enqueues Cloud Task named after jobId
                                                 ▼
                                             history_analysis_worker    [on_task_dispatched,
                                                 │                        timeout_sec=900]
                                                 │ loads blob → in-memory SQLite
                                                 │ pydantic-ai Agent (Opus 5, adaptive thinking)
                                                 │   tools query SQLite; only RESULTS enter context
                                                 │ writes progress → job doc, per tool call
                                                 ▼ writes {status: complete, report, usage}
                                                 │ deletes the Storage blob
iOS  ◀── addSnapshotListener on the job doc ─────┘
```

**The client never polls.** A Firestore `addSnapshotListener` on the job doc delivers progress live
while foregrounded, and — critically — **re-attaches and delivers current state on foreground**, so
backgrounding for two minutes and returning just shows the finished report. That reconnect-and-catch-up
behavior is SDK-provided, not hand-rolled: local persistence is on by default, and the listener tears
its stream down on background and re-establishes on foreground, delivering whatever changed meanwhile.

### What actually happens when the user backgrounds the app

The connection dies; the computation continues; the two designs differ on whether the **result** survives.

| | Submit request | Agent run | Result |
|---|---|---|---|
| **What happens on background** | App gets ~30s under `beginBackgroundTask` (not contractual), then is suspended and can't read the response. Cloud Functions has **no cancellation-on-client-disconnect** — once the request lands, the job doc is written and the task enqueued regardless. | Runs to completion. It's a Cloud Tasks–dispatched function in Google's infra with no connection to the phone — airplane mode, phone off, app deleted, it still finishes. | Written to Firestore. Durable, resumable, waiting. |
| **Under the rejected SSE design** | Same. | Also would have continued server-side. | **Lost.** Streaming into a dead socket with no durable destination, and unresumable because nothing recorded what was produced — a ~$0.23 charge for nothing, and the user re-runs it. |

The only genuinely lossy case left is a submit that never fully arrived — which the client-minted
`jobId` makes free to retry.

**The job design is not protecting the computation. It is protecting the result.**

### Why each piece

| Decision | Rationale |
|---|---|
| **Cloud Tasks** (`tasks_fn.on_task_dispatched`) over a Firestore trigger | `timeout_sec` up to 1800s, plus `retry_config` and `rate_limits.max_concurrent_dispatches` — which doubles as a hard global spend cap. A `firestore_fn.on_document_created` trigger is the simpler fallback (max 540s, weaker retry control, needs its own idempotency guard). |
| **Cloud Storage** for the payload blob | Firestore's 1 MiB document limit is uncomfortably close for a long-history user. The client uploads through `history_analysis_submit`, so **`FirebaseStorage` is not added to the app** — only the function touches Storage. Blob is deleted on completion. *(Simplification if you'd rather not provision Storage: a gzipped `bytes` field on a side doc fits ~10 years of history — but add a size guard.)* |
| **Firestore** for job state + result | Real-time listener on iOS, survives app launches, and gives per-user job history for free. |
| **Firebase Anonymous Auth** | Jobs need an owner. The app has **no user auth at all** today. `signInAnonymously()` is one call, yields a stable `uid`, and makes Firestore security rules expressible so the client reads its own job directly instead of through a function. Also the prerequisite for FCM targeting later. Caveat: per-install, lost on reinstall — fine here. |
| **Client-minted `jobId` as the document ID**, under `users/{uid}/analyses/{jobId}` | See below — this is what makes submission exactly-once *and* crash-proof. |

### Idempotency: a client-minted job id

The client generates a UUIDv4 and **persists it to `UserDefaults` before the network call**, then
submits it. That ordering is the whole trick:

- **A lost response costs nothing.** If the app is backgrounded or the network drops after the server
  created the job but before the response arrived, the client already knows the `jobId` — it just
  attaches the listener. Retrying the submit is safe. With a server-generated id, that same failure
  orphans a running job the client can never find.
- **Firestore enforces uniqueness for free.** Because the token *is* the document ID, the submit handler
  calls `create()` (not `set()`), which fails with `ALREADY_EXISTS` if the doc is there. On that error:
  return the existing job, **do not re-enqueue**. Atomic by construction — no transaction, no index, no
  unique-constraint emulation. Two concurrent submits with the same id: exactly one wins.
- **The subcollection path prevents cross-user collisions.** A client-supplied id in a flat `jobs/{id}`
  collection would let one user's id collide with another's — a confusing failure at best and an
  existence probe at worst. Namespacing under `users/{uid}/` makes collision impossible and reduces the
  security rule to a path comparison. Denormalize `uid` into the doc anyway for the worker and for
  collection-group queries.
- **Validate the token server-side** against a strict UUID regex before using it as a path segment.
- **Name the Cloud Task after the `jobId`** — Cloud Tasks then de-duplicates enqueues itself for ~1 hour,
  as a second layer.

**Two different things, easy to conflate — keep both:**

| Key | Purpose |
|---|---|
| `jobId` (client UUID) | *Transport* idempotency — exactly-once submission, survives lost responses and retries. |
| `historyFingerprint` (hash of row count + last lift timestamp) | *Business* rule — "nothing has changed since your last analysis, here's the cached one." Avoids burning ~$0.23 re-analyzing identical data, and feeds the rate limiter. |

**Worker retries are a separate concern.** Cloud Tasks can redeliver the task. The worker must
transition `queued → running` with a **transactional compare-and-set** and bail if the status is
already `running` or `complete`, so a redelivery never re-runs the agent. Record the Cloud Tasks
retry-count header on the doc so a genuine retry is distinguishable from a duplicate in logs.

### Client SDK additions

`firebase-ios-sdk` 11.6.0 is already the SPM dependency and **leveldb (Firestore's transitive dep) is
already in `Package.resolved`** — so this is adding two *products* to the target, not new packages:
`FirebaseFirestore` and `FirebaseAuth`. (Currently linked: `FirebaseCore`, `FirebaseFunctions`,
`FirebaseCrashlytics`, `FirebaseAnalyticsWithoutAdIdSupport`.)

### Notifying the user when a backgrounded job finishes

1. **v1 — listener on reopen.** No notification. Reopening the app shows the finished report instantly.
   Ship this first; it's zero extra infrastructure.
2. **v1.5 — local notification via the existing `BGAppRefreshTask`.** `BackgroundFetchManager` already
   registers `com.heavier.workout_trends.refresh`; a completed-job check there can fire a local
   notification through the existing `NotificationManager` (which already handles authorization,
   opt-in, and a `WORKOUT_SUMMARY` category). Cheap, but firing is at iOS's discretion.
3. **v2 — FCM push** from the worker on completion. Needs an APNs key, `FirebaseMessaging`, and a
   device token stored on the job doc. Most reliable; do it once the feature proves out.

### What this changes about data handling

Today, lift data already goes to this backend transiently (`workout_trends`, `workout_summary`,
`exercise_goal`) and nothing is retained. **This design persists user data server-side for the first
time** — the job doc and its report. That is a real posture change and needs to be deliberate:

- Firestore **TTL policy** on an `expiresAt` field (suggest 30 days) so reports self-delete.
- Storage blob deleted as soon as the worker finishes with it.
- Security rules denying all cross-uid reads.
- It makes the already-stale marketing privacy policy (`www/data/privacypolicy.en.yml` still says
  *"We don't ask for or store any personal information"*) materially more wrong. Flagged below.

---

## Part 3 — The agent

### Tool surface

In-memory SQLite schema. One `lifts` row = one **set-group** (`sets × reps @ weight`) — this must be
stated in the system prompt or volume math will be wrong. `weight = 0` means bodyweight
(`Lift+Bodyweight.swift`), which matters because core work is heavily bodyweight and naive
tonnage would report it as zero.

```sql
CREATE TABLE exercises (id TEXT PRIMARY KEY, name TEXT, movement_type TEXT);  -- push|pull|legs|core|unknown
CREATE TABLE lifts (id TEXT PRIMARY KEY, exercise_id TEXT, day TEXT, ts TEXT,
                    sets INT, reps INT, weight REAL, notes TEXT);
CREATE VIEW lift_rows AS
  SELECT l.*, e.name AS exercise, e.movement_type FROM lifts l JOIN exercises e ON e.id = l.exercise_id;
```

Five tools — small enough that tool search is unnecessary:

| Tool | Why it exists |
|---|---|
| `overview()` | Deterministic seed digest (date range, session count, per-type frequency at 4/12/52wk + lifetime, top 15 exercises, current plateau flags). ~600 tokens. **Pre-seed into the first user message** rather than making the agent call it — saves a round trip. |
| `query(sql)` | The workhorse. SELECT-only. Gives the agent full freedom without guessing at a tool surface. |
| `exercise_progression(exercise, granularity)` | Per-period best set, estimated 1RM (Epley), volume. Dedicated so est-1RM and "best set" stay *consistent across the whole report* — expressed ad-hoc in SQL, the agent will redefine them per call. |
| `movement_type_frequency(from, to, bucket)` | Sessions/week per movement type. Dedicated because "a session" is a derived day-bucket, not a table, and must match the app's own bucketing. |
| `detect_plateaus(min_weeks, min_sessions)` | The most load-bearing claim in the output. Dedicated so it is deterministic and unit-testable. |

Follows Anthropic's own guidance (`shared/agent-design.md`): start broad (`query`), promote to
dedicated tools where you need determinism, consistency, or auditability.

**`query` guardrails (required):** open with `PRAGMA query_only=ON`; reject anything not beginning with
`SELECT`/`WITH`; reject multiple statements; set a progress-handler statement timeout; cap results
(~200 rows) and truncate the serialized result to a token ceiling.

### Model choice

Start on **`claude-opus-5`** with `thinking: {type: "adaptive"}` and `output_config: {effort: "high"}`.
Context is no longer the differentiator once the design is agentic — Opus 5 and Fable 5 are both 1M —
so the choice is purely reasoning quality vs. cost ($5/$25 vs $10/$50). A/B against `claude-fable-5`
on real histories before paying 2×.

**API gotchas that will 400 on both models** (the current code targets Sonnet 4.5, which tolerates these):

- `budget_tokens` is **removed** — use adaptive thinking.
- Sampling params (`temperature`, `top_p`, `top_k`) are **removed**. Verify `pydantic-ai`'s
  `ModelSettings` isn't defaulting a `temperature` through — the most likely first-run failure.
- Assistant prefill is rejected.
- Use the exact undated IDs `claude-opus-5` / `claude-fable-5` — **not** date-suffixed, unlike the
  existing `claude-sonnet-4-5-20250929` constant.
- Fable 5 additionally: thinking always on, requires 30-day data retention, and should carry the
  server-side `fallbacks` parameter for `stop_reason: "refusal"`.

### Reusing what already exists

- `API/functions/llm_agents.py` — `lazy_agent()` (deferred build so `SecretParam.value` resolves inside
  the handler). Reuse. `stream_sse()` is *not* needed here; progress goes to Firestore instead.
- `API/functions/usage_logger.py` — `track()`. **Add `claude-opus-5` ($5/$25) and `claude-fable-5`
  ($10/$50) rows to `PRICING`**, which currently only has Sonnet 4.5 / Haiku 4.5.
- `API/functions/model_config.py` — add the new model constants here rather than inline.
- `workout_trends_core.py` — the `[static, CachePoint, dynamic]` prompt-caching split to mirror.
- `Lift+Volume.swift`, `Lift+Weight.swift` (`weightLocalized`), `TrainingSplit.swift`, and
  `MovementType` (`View/Common/LiftsCalendarView/DayLabel.swift`) for the client-side export.

---

## Part 4 — Implementation

### Cost & abuse control (required before the endpoint is public)

The existing streaming endpoints are unauthenticated `on_request` functions with no App Check. That is
survivable today because they're cheap and short. **This one is neither** — a multi-minute Opus 5 agent
loop at ~$0.23/call is a direct cost-amplification target. The job model makes this tractable:

1. **Firebase App Check** on `history_analysis_submit`.
2. **Anonymous Auth uid** required; reject unauthenticated submits.
3. **Per-uid rate limit** — a Firestore count query over recent jobs (suggest 1/day, 3/week).
4. **`rate_limits.max_concurrent_dispatches`** on the task queue as a global ceiling.
5. **Idempotency** — client-minted `jobId` as the doc ID under `users/{uid}/analyses/`, via an atomic
   `create()`; plus a `historyFingerprint` check to skip re-analysis of unchanged data; plus a
   transactional `queued → running` CAS in the worker. See *Idempotency* in Part 2.

### Backend — `API/functions/`

1. **`history_db.py`** — build in-memory SQLite from the payload; schema + indices on `(day)` and
   `(exercise_id, day)`; input validation and row-count cap.
2. **`history_analysis_tools.py`** — the five tools as plain typed functions over a
   `sqlite3.Connection`. No agent imports, so they're directly unit-testable.
3. **`history_analysis_core.py`** — system prompt (schema, set-group semantics, bodyweight convention,
   output shape, and an explicit *"never state a number you did not get from a tool"*), agent via
   `lazy_agent`, `@agent.tool` registration, `overview()` seed, `CachePoint` after the static block.
4. **`history_analysis_submit.py`** — `https_fn.on_request`. Verify App Check + auth, **validate the
   client `jobId` against a strict UUID regex**, check `historyFingerprint` against the last completed
   job, gunzip-check, write blob to Storage, `create()` the job doc (returning the existing job on
   `ALREADY_EXISTS` without re-enqueuing), enqueue a Cloud Task **named after the `jobId`**, return
   `{jobId}`. Must stay fast.
5. **`history_analysis_worker.py`** — `tasks_fn.on_task_dispatched(timeout_sec=900,
   memory=MemoryOption.GB_1, retry_config=..., rate_limits=..., secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN])`.
   Transactional `queued → running` CAS first — bail if already running/complete. Then load blob →
   SQLite → run agent → write progress per tool call → write final report → delete blob.
   Write progress at **tool-call granularity, not per token** (Firestore's ~1 write/sec/doc guidance;
   12–14 writes over 90s is comfortable).
6. **`firestore.rules`** — `match /users/{uid}/analyses/{jobId}`: read only when
   `request.auth.uid == uid`; **`allow write: if false`** (only the Admin SDK writes; submits go through
   the function). **`firestore.indexes.json`** for the per-uid recent-jobs query. TTL policy on `expiresAt`.
7. Register in `main.py`; pricing rows in `usage_logger.py`; constants in `model_config.py`.
8. **Tests** in `API/functions/tests/` — `test_history_analysis_tools.py` against a synthetic fixture DB
   with a *planted* plateau and a *known* push frequency, asserting exact values; plus SELECT-only
   injection tests for `query`; plus a dedup/idempotency test.

### Client — `Heavier/View/Screens/HistoryAnalysis/`

Per `CLAUDE.md`: feature-specific services co-locate with the view; no Core Data access in views;
extract literals into a caseless `Constants` enum.

1. **`LiftHistoryExport.swift`** — full-history export on
   `PersistenceController.shared.container.performBackgroundTask`. Set `fetchBatchSize` and
   `relationshipKeyPathsForPrefetching = ["exercise"]` to avoid N+1 faulting across thousands of rows.
   Compact JSON, gzipped via `NSData.compressed(using: .zlib)`.
   Day bucketing must use **one** timezone convention — note the existing inconsistency where
   `WorkoutTrendsService`'s `ymdFormatter` is local-time while `TrainingSplit.swift` pins UTC, so those
   two payloads disagree at day boundaries. Pick local, document it, don't inherit the split.
2. **`HistoryAnalysisJob.swift`** — `Codable` job model mirroring the Firestore doc
   (`status`, `progress`, `report`, `error`, `createdAt`, `expiresAt`).
3. **`HistoryAnalysisService.swift`** — `@MainActor ObservableObject`. Ensures anonymous auth; **mints
   the `jobId` and persists it to `UserDefaults` *before* submitting**; exports; submits (wrapped in
   `beginBackgroundTask` so the ~70 KB upload survives a backgrounding mid-submit); attaches
   `addSnapshotListener` on `users/{uid}/analyses/{jobId}` regardless of whether the submit response
   arrived. On launch, if a persisted in-flight `jobId` exists, attach immediately — this is what makes
   the kill-and-relaunch case work. Re-attach on `scenePhase == .active`, detach on `.background`.
   Clear the persisted id once the job reaches a terminal state.
4. **`HistoryAnalysisView.swift`** — presentation only. Progress list while running, `MarkdownUI` for
   the report (already a dependency, already used by `WorkoutTrendsView`).
5. **Add all new `.swift` files to `Heavier.xcodeproj/project.pbxproj` by hand.** Despite `CLAUDE.md`
   mentioning `xcodegen`, there is no `project.yml`/XcodeGen/Tuist config — the pbxproj is
   hand-maintained. Add `FirebaseFirestore` + `FirebaseAuth` products to the `Overload` target.
   Test files go to the `OverloadTests` target.

### Nice consequence worth building toward

Because jobs persist per-uid, past analyses are queryable for free — "here's how your analysis changed
over six months" is then a list view over existing data, not a new backend feature.

---

## Verification

1. **Tool correctness first, in isolation.** `pytest API/functions/tests/test_history_analysis_tools.py`
   against a synthetic history with a deliberately planted 31-week plateau and a known 1.0/week push
   frequency. Every tool must return the exact planted value. Do this before any model is involved.
2. **`query` guardrails.** Assert `DROP`, `ATTACH`, `PRAGMA`, multi-statement, and non-SELECT inputs are
   rejected, and that a huge result set is truncated rather than returned whole.
3. **Token budget.** Run `messages.count_tokens` on a real 3-year export's *seed digest and tool results*
   to confirm working context stays in the low tens of thousands, replacing the ~3.4 chars/token
   heuristic in the tables above with measured numbers.
4. **End-to-end against real data.** Run the worker locally (Firebase emulator) against a 3-year export;
   confirm every numeric claim in the output traces to a tool result — that's the actual acceptance
   criterion, since *supporting evidence* is the feature. Check `usage_logger` for real per-analysis cost.
5. **The backgrounding case, explicitly.** Kick off an analysis on device, background the app
   immediately, wait 3 minutes, reopen — the finished report must be there. Then repeat with a full app
   kill and relaunch. This is the scenario that motivated the design; test it directly.
6. **Idempotency, all three layers.** (a) Double-tap submit → one job, one charge. (b) **Kill the app
   mid-submit, relaunch** → the persisted `jobId` re-attaches to the *same* job, no orphan and no second
   charge; re-submitting the same id returns the existing job without re-enqueuing. (c) Force a Cloud
   Tasks retry → the `queued → running` CAS bails and the agent doesn't re-run. Also confirm a malformed
   or non-UUID `jobId` is rejected, and that an unchanged `historyFingerprint` returns the cached report
   instead of spending.
7. **Rate limit + App Check.** Confirm an unauthenticated submit is rejected and that the per-uid cap holds.
8. **Model A/B.** Same export through `claude-opus-5` and `claude-fable-5`; compare quality against the
   measured cost delta before committing to Fable.
9. **Export performance.** Confirm the full-history export doesn't block the main thread on a seeded
   multi-year Core Data store.

## Explicitly out of scope

- `WorkoutTrends` and its 14-day path — untouched.
- On-device Foundation Models (not viable for this feature; see Part 1).
- FCM push notifications (v2; v1 relies on the Firestore listener re-attaching on foreground).
- Non-anonymous user accounts / cross-device sync.
- The stale marketing privacy policy and the missing `PrivacyInfo.xcprivacy`. Both are real pre-existing
  gaps that server-side result retention makes more conspicuous — flagging, not fixing, but they should
  be addressed before this ships publicly.
