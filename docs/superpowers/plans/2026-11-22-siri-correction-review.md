# Siri Name-Correction Review PRs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Collect judged Siri mishearing pairs on the server, propose them daily in a PR, write approved pairs to Firestore on merge, and serve them to every user who has the target exercise.

**Architecture:** `exercise_name_correction_check` records judged-yes pairs in Firestore when the app opts in. A daily GitHub Actions workflow runs a script that exports pending pairs, asks Claude once for keep/drop, writes a batch JSON and opens a PR. A second workflow applies merged batches to Firestore. The two Siri resolvers apply trusted pairs by exact match, behind a Remote Config flag. The iOS app adds an opt-in toggle and handles the new `pooled_correction` source.

**Tech Stack:** Python 3.13, Firebase Functions (Python), firebase-admin Firestore, pydantic / pydantic-ai, GitHub Actions + `gh`, Swift / App Intents, Core Data, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-22-siri-correction-review-design.md`

## Global Constraints

- Two PRs. **Backend PR** on branch `claude/siri-correction-review` (already holds the spec and this plan): Tasks B1–B7. **iOS PR** on a new branch from `main` after the backend PR is merged and deployed: Tasks I1–I3.
- Every new request field is optional; an old app must behave exactly as today.
- Internationalization (CLAUDE.md): input names are in any language or script; never match English words in code; names are compared case-insensitively (`casefold`) and never translated; LLM prompts say input can be any language and give examples in several scripts; integration tests cover non-English pairs.
- No magic numbers: every literal goes in a documented `Constants` (Python class / Swift caseless enum).
- Data access never in SwiftUI views; new `.swift` files added to `Heavier.xcodeproj/project.pbxproj` (tests to `OverloadTests`).
- Firestore layout: `siri_mishearings/{lang}` (doc `{language}`) → `pairs/{pairId}` → `contributors/{contributorKey}`.
- Pair statuses: `pending` · `trusted` · `rejected` · `blocked`. Apply never overwrites `blocked`.
- `pairId` = SHA-256 hex of `lang + "\n" + casefold(heard) + "\n" + casefold(exercise)`, names whitespace-collapsed first.
- Language key = primary subtag of `preferredLanguage`, lowercased (`en-US` → `en`, `zh-Hans-CN` → `zh`); empty/missing → none.
- Contributor key = HMAC-SHA256(secret `SIRI_POOL_HMAC_KEY`, uid), hex. Contributor docs carry `expiresAt` = now + 180 days.
- Review config `API/siri_corrections/config.json`: `{"min_users": 1, "max_pairs_per_batch": 50, "model": "claude-sonnet-5-5"}`.
- Review workflow cron `0 10 * * *` (10:00 UTC) plus `workflow_dispatch` with boolean input `dry_run`. One open PR labelled `siri-corrections` at a time (dry runs ignore this).
- Batches live in `API/siri_corrections/batches/YYYY-MM-DD-HHMM.json` — outside `API/functions`, so merging never triggers a functions deploy.
- Serving flag: Remote Config server parameter `siri_pool_use`, default off. Trusted-pair cache TTL 10 minutes.
- Response source string for pooled matches: `pooled_correction`; response field `pooledCorrection: {"heard", "exercise"}`. Request field for per-user suppression: `pooled_suppressed: [heard, ...]`.

## Review Focus

1. **Opted in but unauthenticated** (anonymous sign-in failed or no network for Auth): the check still returns its judgements and records nothing. → test in B2.
2. **Firestore unavailable while recording**: the check still returns its judgements; the error goes to `log_exception`. → test in B2.
3. **Hand-edited batch is malformed** (bad JSON shape, or an `approve` entry whose `pairId` doesn't match its `lang`/`heard`/`exercise`): apply writes nothing and the workflow fails. → test in B5.
4. **Pooled pair whose heard name is one of the user's real exercises**: never applied, so "Drag Curl" stays "Drag Curl" for a user who logs it. → test in B6.
5. **Claude's answer omits, duplicates or invents pairIds**: missing → dropped with reason "no verdict"; unknown ids ignored; first verdict per id wins. → test in B3.

## Owner setup (one-time, before merging the backend PR)

The executor puts this checklist in the backend PR body; the owner does it.

- [ ] `firebase functions:secrets:set SIRI_POOL_HMAC_KEY` (any long random string). The deploy fails without it.
- [ ] `firebase deploy --only firestore:indexes` from `API/` (the CI deploy is functions-only) to turn on the contributor TTL.
- [ ] GitHub → Settings → Actions → General → "Allow GitHub Actions to create and approve pull requests".
- [ ] Give the `FIREBASE_SERVICE_ACCOUNT` service account Firestore read/write (`roles/datastore.user`) if the first apply run fails with a permission error.
- [ ] Remote Config **Server** template: add boolean `siri_pool_use` = false.
- [ ] Before the toggle is shown to anyone but the owner: add the privacy-policy line about contributing Siri mishearings (spec §6).

Firestore rules need no change: `API/firestore.rules` already denies all client access outside `users/{uid}/analyses`, and the Admin SDK bypasses rules.

---

## Part 1 — Backend PR

### Task B1: Shared pooling helpers

**Files:**
- Create: `API/functions/siri_pool.py`
- Modify: `API/functions/name_corrections.py` (make `_clean_name` public as `clean_name`; keep callers working)
- Test: `API/functions/tests/test_siri_pool.py`

**Interfaces:**
- Produces:
  - `COLLECTION = "siri_mishearings"`, `PAIRS = "pairs"`, `CONTRIBUTORS = "contributors"`
  - `class Status: PENDING="pending"; TRUSTED="trusted"; REJECTED="rejected"; BLOCKED="blocked"`
  - `class Constants: CONTRIBUTOR_TTL_DAYS = 180`
  - `language_key(preferred: str | None) -> str | None`
  - `pair_id(lang: str, heard: str, exercise: str) -> str`
  - `contributor_key(uid: str, secret: str) -> str`
  - `name_corrections.clean_name(value: Any) -> str | None` (renamed from `_clean_name`)

- [ ] **Step 1: Write the failing tests**

```python
def test_language_key_takes_primary_subtag():
    assert language_key("en-US") == "en"
    assert language_key("zh-Hans-CN") == "zh"
    assert language_key("DE") == "de"
    assert language_key("") is None
    assert language_key(None) is None

def test_pair_id_ignores_case_and_spacing():
    assert pair_id("en", "Weighted  Tricep Tip", "weighted tricep dip") == pair_id("en", "weighted tricep tip", "Weighted Tricep Dip")

def test_pair_id_differs_by_language():
    assert pair_id("en", "a", "b") != pair_id("de", "a", "b")

def test_pair_id_is_sha256_hex():
    assert len(pair_id("ja", "レッグカール", "レッグ・カール")) == 64

def test_contributor_key_is_keyed_and_stable():
    assert contributor_key("uid1", "s") == contributor_key("uid1", "s")
    assert contributor_key("uid1", "s") != contributor_key("uid1", "t")
    assert "uid1" not in contributor_key("uid1", "s")
```

- [ ] **Step 2: Run — expect FAIL (module missing)**

Run: `cd API/functions && source ../.venv/bin/activate && python -m pytest tests/test_siri_pool.py -v`

- [ ] **Step 3: Implement `siri_pool.py`; rename `_clean_name` → `clean_name` in `name_corrections.py`**

`pair_id` cleans names with `clean_name` then `casefold()`s them before hashing.

- [ ] **Step 4: Run — expect PASS; also `python -m pytest tests/test_name_corrections.py -v` still passes**

- [ ] **Step 5: Commit** `git commit -m "Add shared helpers for pooled Siri mishearings"`

---

### Task B2: Record judged pairs from `exercise_name_correction_check`

**Files:**
- Modify: `API/functions/exercise_name_correction_check_core.py` (judgements carry a score)
- Modify: `API/functions/exercise_name_correction_check.py` (new fields, secret, recording)
- Create: `API/functions/siri_pool_store.py`
- Modify: `API/functions/shared_params.py` (`SIRI_POOL_HMAC_KEY = SecretParam("SIRI_POOL_HMAC_KEY")`)
- Modify: `API/firestore.indexes.json` (TTL `fieldOverrides` entry: `collectionGroup: "contributors"`, `fieldPath: "expiresAt"`, `ttl: true`, `indexes: []`)
- Test: `API/functions/tests/test_siri_pool_store.py`, `API/functions/tests/test_exercise_name_correction_check.py`

**Interfaces:**
- Consumes: B1 helpers.
- Produces:
  - `AttemptJudgement.score: float | None = None` (Jev probability; `None` on the Claude fallback or when ruled out in code). The callable's response keeps only `heard_name` and `is_mishearing` (`model_dump(include=...)`).
  - `siri_pool_store.next_pair_fields(existing: dict | None, *, heard: str, exercise: str, new_contributor: bool, score: float | None, now: datetime) -> dict` — pure; the full document to write.
  - `siri_pool_store.record_judged_pairs(db, *, lang: str, contributor: str, exercise: str, judgements: list[AttemptJudgement], now: datetime) -> None` — one Firestore transaction per judged-yes attempt; also `set({"language": lang}, merge=True)` on `siri_mishearings/{lang}`.
  - Request fields `preferredLanguage: str` and `pool: bool` on the callable.

- [ ] **Step 1: Write the failing tests**

```python
# test_siri_pool_store.py
NOW = datetime(2026, 11, 22, tzinfo=timezone.utc)

def test_new_pair_starts_pending_with_one_user():
    doc = next_pair_fields(None, heard="tricep tip", exercise="Tricep Dip", new_contributor=True, score=0.9, now=NOW)
    assert doc["status"] == "pending"
    assert (doc["users"], doc["confirmations"]) == (1, 1)
    assert doc["firstSeen"] == doc["lastSeen"] == NOW
    assert doc["lastScore"] == 0.9

def test_repeat_contributor_counts_confirmation_not_user():
    first = next_pair_fields(None, heard="a", exercise="b", new_contributor=True, score=None, now=NOW)
    doc = next_pair_fields(first, heard="a", exercise="b", new_contributor=False, score=0.7, now=NOW)
    assert (doc["users"], doc["confirmations"]) == (1, 2)

@pytest.mark.parametrize("status", ["trusted", "rejected", "blocked"])
def test_reviewed_status_is_preserved(status):
    existing = next_pair_fields(None, heard="a", exercise="b", new_contributor=True, score=None, now=NOW) | {"status": status}
    assert next_pair_fields(existing, heard="a", exercise="b", new_contributor=True, score=None, now=NOW)["status"] == status

# test_exercise_name_correction_check.py (callable-level; patch siri_pool_store.record_judged_pairs and firestore client)
def test_records_only_when_pool_and_auth(...):        # pool=True + auth → called once with lang "en"
def test_no_record_without_pool_flag(...):            # pool missing/False → not called
def test_no_record_without_auth(...):                 # Review Focus 1: req.auth None → not called, judgements returned
def test_no_record_without_language(...):             # preferredLanguage "" → not called
def test_recording_failure_does_not_fail_check(...):  # Review Focus 2: record raises → response unchanged, log_exception called
def test_response_has_no_score_field(...):            # corrections entries keys == {"heard_name", "is_mishearing"}
def test_jev_score_reaches_judgement():               # judge_attempts(...)[0].score == YES (Jev faked as in this file)
```

- [ ] **Step 2: Run — expect FAIL**

Run: `python -m pytest tests/test_siri_pool_store.py tests/test_exercise_name_correction_check.py -v`

- [ ] **Step 3: Implement**

- `judge_attempts` keeps Jev probabilities (refactor `_judge_with_jev` to return the probability; threshold applied in `judge_attempts`).
- `record_judged_pairs` uses `@firestore.transactional`: read contributor doc; if absent, create it with `firstSeen` and `expiresAt = now + Constants.CONTRIBUTOR_TTL_DAYS`; read pair doc; write `next_pair_fields(...)`. Only `is_mishearing` attempts are recorded.
- The callable: after judging, if `data.get("pool") is True`, `req.auth` has a uid and `language_key(...)` is not None → `record_judged_pairs(...)` with `contributor_key(uid, SIRI_POOL_HMAC_KEY.value)`, inside `try/except Exception` → `log_exception(FUNCTION_NAME, e, ...)`. Add `SIRI_POOL_HMAC_KEY` to the decorator's `secrets`. Import `firebase_admin.firestore` inside the function (see the import-cost note in `vocabulary.py`).

- [ ] **Step 4: Run — expect PASS; then the full unit suite `python -m pytest -m "not integration" -q`**

- [ ] **Step 5: Commit** `git commit -m "Record judged Siri mishearings when the app opts in to pooling"`

---

### Task B3: Review script core

**Files:**
- Create: `API/siri_corrections/config.json` (values from Global Constraints)
- Create: `API/siri_corrections/review_core.py`
- Modify: `API/functions/tests/conftest.py` (also put `API/siri_corrections` on `sys.path`)
- Modify: `.github/workflows/api-unit-tests.yml` (add `API/siri_corrections/**` to both `paths` lists)
- Test: `API/functions/tests/test_siri_corrections_review.py`

**Interfaces:**
- Consumes: B1 (`Status`, `pair_id`), `vocabulary.vocabulary_get_exercises`, `llm_agents.lazy_agent`.
- Produces:
  - `class Config(BaseModel): min_users: int; max_pairs_per_batch: int; model: str` and `load_config(path: Path) -> Config`
  - `class Pair(BaseModel): pairId: str; lang: str; heard: str; exercise: str; users: int; confirmations: int; lastScore: float | None; firstSeen: datetime`
  - `class Verdict(BaseModel): pairId: str; keep: bool; reason: str`
  - `select_pairs(pairs: list[Pair], vocabulary: list[str], config: Config) -> list[Pair]` — `users >= min_users`, exercise in vocabulary (casefold), heard ≠ exercise (casefold), oldest `firstSeen` first, capped.
  - `merge_verdicts(pairs: list[Pair], verdicts: list[Verdict]) -> dict[str, Verdict]` — one per pair; missing → `keep=False, reason="no verdict"`; unknown ids ignored; first per id wins.
  - `build_batch(batch_date: date, config: Config, pairs: list[Pair], verdicts: dict[str, Verdict]) -> dict` — the spec's batch shape (`batch`, `min_users`, `model`, `considered`, `approve`, `dropped`); `considered` = all pair ids.
  - `pr_body(batch: dict) -> str` — approve table, dropped table, reviewer instructions (spec §2 wording), and nothing user-identifying.
  - `review_with_claude(pairs: list[Pair], model: str) -> list[Verdict]` — one structured call.

- [ ] **Step 1: Write the failing tests**

```python
def test_select_filters_and_orders(): ...
    # pairs: users 0 (dropped when min_users=1), exercise not in vocab (dropped), heard==exercise in other case (dropped),
    # two valid with firstSeen t2,t1 → returned [t1, t2]
def test_select_caps_at_max_pairs(): ...          # 3 valid, max 2 → 2 oldest
def test_merge_verdicts_handles_bad_answers():    # Review Focus 5
    merged = merge_verdicts([p1, p2], [Verdict(pairId=p1.pairId, keep=True, reason="x"),
                                       Verdict(pairId=p1.pairId, keep=False, reason="dup"),
                                       Verdict(pairId="unknown", keep=True, reason="y")])
    assert merged[p1.pairId].keep is True
    assert merged[p2.pairId] == Verdict(pairId=p2.pairId, keep=False, reason="no verdict")
    assert set(merged) == {p1.pairId, p2.pairId}
def test_build_batch_shape():
    batch = build_batch(date(2026, 11, 22), cfg, [p1, p2], merged)
    assert batch["batch"] == "2026-11-22"
    assert batch["considered"] == [p1.pairId, p2.pairId]
    assert [a["pairId"] for a in batch["approve"]] == [p1.pairId]
    assert [d["pairId"] for d in batch["dropped"]] == [p2.pairId]
    assert set(batch["approve"][0]) == {"pairId", "lang", "heard", "exercise", "users", "confirmations", "lastScore", "reason"}
def test_pr_body_lists_pairs_and_instructions():  # contains both heard names, "approve", "dropped", and the move-to-approve instruction
def test_config_file_values():                    # load_config(repo file) == Config(min_users=1, max_pairs_per_batch=50, model="claude-sonnet-5-5")
```

- [ ] **Step 2: Run — expect FAIL**

Run: `python -m pytest tests/test_siri_corrections_review.py -v`

- [ ] **Step 3: Implement `review_core.py`**

Prompt for `review_with_claude`: pairs passed as a JSON array (data, not instructions). It says names can be in any language or script, must not be translated, and gives example pairs in English, Spanish, German, Japanese and Russian. For each pair it asks: is `heard` plausibly speech recognition in `lang` mishearing `exercise`, and would mapping it risk replacing a different real exercise? Output type `list[Verdict]` via `lazy_agent`, with `model` from config.

- [ ] **Step 4: Run — expect PASS**

- [ ] **Step 5: Commit** `git commit -m "Add review core for daily Siri correction batches"`

---

### Task B4: Review CLI and daily workflow

**Files:**
- Create: `API/siri_corrections/review.py`
- Create: `.github/workflows/siri-corrections-review.yml`
- Test: `API/functions/tests/test_siri_corrections_review.py` (CLI tests)

**Interfaces:**
- Consumes: B3.
- Produces:
  - `load_pending_pairs(db) -> list[Pair]` — for each doc in `siri_mishearings`, query `pairs` where `status == "pending"`.
  - `run(*, db, today: date, config: Config, out_dir: Path, dry_run: bool, reviewer=review_with_claude, vocabulary_loader=vocabulary_get_exercises) -> Path | None` — returns the written batch path, or `None` when nothing survives selection. Dry run prints the batch JSON and PR body to stdout and writes nothing.
  - CLI: `python review.py [--dry-run] [--out-dir DIR]`; writes `pr_body.md` next to the batch for the workflow; exit 0 in all non-error cases.

- [ ] **Step 1: Write the failing tests** (fake `db`, fake reviewer, `tmp_path`)

```python
def test_run_writes_batch_named_by_date(tmp_path): ...   # path == tmp_path / "2026-11-22.json"; json loads; pr_body.md exists
def test_run_returns_none_when_nothing_selected(tmp_path): ...  # no files written
def test_dry_run_writes_nothing_and_prints(tmp_path, capsys): ...  # no files; stdout contains '"batch": "2026-11-22"'
def test_reviewer_not_called_when_nothing_selected(tmp_path): ...
```

- [ ] **Step 2: Run — expect FAIL**

- [ ] **Step 3: Implement `review.py` and the workflow**

Workflow `siri-corrections-review.yml`:
- `on: schedule: - cron: '0 10 * * *'` and `workflow_dispatch: inputs: dry_run: {type: boolean, default: false}`.
- `permissions: contents: write, pull-requests: write`.
- Steps: checkout; Python 3.13; `pip install -r API/functions/requirements.txt`; `google-github-actions/auth@v2` with `secrets.FIREBASE_SERVICE_ACCOUNT`.
- Unless dry run: `gh pr list --label siri-corrections --state open --json number -q length`; non-zero → exit early with a notice.
- Run `python API/siri_corrections/review.py` (with `--dry-run` when the input is set), `ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}`.
- If a batch file was written: `gh label create siri-corrections --force`; create branch `siri-corrections/<date>`; commit only the batch file; push; `gh pr create --label siri-corrections --title "Siri name corrections <date>" --body-file <pr_body.md>`. `GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}`. Never commit `pr_body.md`.

- [ ] **Step 4: Run — expect PASS; lint the workflow with `actionlint` if installed, else `python -c "import yaml,sys; yaml.safe_load(open(sys.argv[1]))" .github/workflows/siri-corrections-review.yml`**

- [ ] **Step 5: Commit** `git commit -m "Add daily Siri correction review workflow with dry-run mode"`

---

### Task B5: Apply merged batches to Firestore

**Files:**
- Create: `API/siri_corrections/apply_core.py`, `API/siri_corrections/apply.py`
- Create: `.github/workflows/siri-corrections-apply.yml`
- Test: `API/functions/tests/test_siri_corrections_apply.py`

**Interfaces:**
- Consumes: B1 (`pair_id`, `Status`), B3 batch shape.
- Produces:
  - `class BatchError(ValueError)`
  - `validate_batch(batch: dict) -> None` — raises `BatchError` on a missing key, wrong type, an `approve`/`dropped` entry whose `pairId != pair_id(lang, heard, exercise)`, or an `approve` id not in `considered` (moving a dropped entry into `approve` keeps it in `considered`).
  - `class Update(BaseModel): pairId: str; lang: str; heard: str; exercise: str; status: str` 
  - `plan_updates(batch: dict, current_status: dict[str, str | None]) -> list[Update]` — approve → `trusted`; `considered` − approve → `rejected`; skip any pair whose current status is `blocked`. Rejected entries take `lang`/`heard`/`exercise` from `dropped`.
  - `apply_batch(db, batch: dict, batch_name: str) -> int` — validates first (nothing written on error), reads current statuses, upserts each update with `status` and `reviewedBatch`; creates missing pairs with `users=0, confirmations=0`; returns count written.
  - CLI: `python apply.py <batch.json> [...]`, non-zero exit on `BatchError`.

- [ ] **Step 1: Write the failing tests**

```python
def test_plan_approves_and_rejects(): ...   # approve [a], considered [a,b] → [a trusted, b rejected]
def test_plan_never_touches_blocked(): ...  # current {"a": "blocked"} → no update for a
def test_validate_rejects_tampered_pair_id(): ...   # Review Focus 3: approve[0]["heard"] edited → BatchError
def test_validate_rejects_missing_keys(): ...       # del batch["considered"] → BatchError
def test_apply_writes_nothing_on_invalid_batch(): ... # fake db sees zero writes
def test_apply_is_idempotent(): ...          # applying twice → same final docs
def test_apply_creates_missing_trusted_pair(): ...  # pair absent → doc with status trusted, users 0
```

- [ ] **Step 2: Run — expect FAIL**

- [ ] **Step 3: Implement; workflow `siri-corrections-apply.yml`**

- `on: push: branches: [main], paths: ['API/siri_corrections/batches/**']` and `workflow_dispatch: inputs: batch: {type: string, required: true}` (a batch name like `2026-11-22`).
- Push: apply the batch files changed in the push (`git diff --name-only ${{ github.event.before }} ${{ github.sha }} -- API/siri_corrections/batches/`; checkout with `fetch-depth: 0`). Dispatch: apply `API/siri_corrections/batches/<batch>.json`.
- Same Python/auth setup as B4.

- [ ] **Step 4: Run — expect PASS**

- [ ] **Step 5: Commit** `git commit -m "Apply merged Siri correction batches to Firestore"`

---

### Task B6: Serve trusted pairs in both resolvers

**Files:**
- Create: `API/functions/siri_pool_serving.py`
- Modify: `API/functions/lift_resolve_params.py`, `API/functions/exercise_resolve_name_v2.py`
- Test: `API/functions/tests/test_siri_pool_serving.py`, `tests/test_lift_resolve_params.py`, `tests/test_exercise_resolve_name_v2.py`

**Interfaces:**
- Consumes: B1, `feature_flags.is_enabled`, `name_corrections.NameCorrection`/`correction_for`/`parse_name_corrections`.
- Produces:
  - `POOL_FLAG = "siri_pool_use"`; `POOLED_CORRECTION_SOURCE = "pooled_correction"`
  - `class Constants: CACHE_TTL_SECONDS = 600`
  - `trusted_pairs(lang: str, *, clock=time.monotonic) -> list[NameCorrection]` — cached per language; non-blocking refresh like `feature_flags.py`; any failure → `[]` (logged).
  - `pooled_corrections_for(pairs: list[NameCorrection], *, recent_exercises: list[str], personal: list[NameCorrection], suppressed: list[str]) -> list[NameCorrection]` — keep where exercise ∈ recent (casefold), heard ∉ recent, heard not a personal heard, heard not suppressed; when one heard maps to several exercises, drop that heard entirely.
  - `pooled_match(name: str | None, *, lang: str | None, recent_exercises, personal, suppressed) -> NameCorrection | None` — flag off, no lang, or no match → `None`.
  - Response additions in both resolvers: on a pooled match, the name becomes `exercise`, the source becomes `"pooled_correction"` (`nameSource` in `lift_resolve_params`, `source` in v2), and `"pooledCorrection": {"heard": ..., "exercise": ...}`.
  - Request field `pooled_suppressed: list[str]`, parsed with `clean_name`, at most `name_corrections.Constants.MAX_CORRECTIONS`.

- [ ] **Step 1: Write the failing tests**

```python
def test_keeps_pair_for_users_exercise(): ...      # recent ["Weighted Tricep Dip"], pair tip→Dip → kept
def test_drops_pair_user_lacks(): ...              # recent ["Bench Press"] → []
def test_never_hijacks_real_exercise():            # Review Focus 4
    pairs = [NameCorrection(heard="Drag Curl", exercise="Leg Curl")]
    assert pooled_corrections_for(pairs, recent_exercises=["Leg Curl", "drag curl"], personal=[], suppressed=[]) == []
def test_personal_wins(): ...                      # personal heard "tricep tip" → pooled pair dropped
def test_suppressed_dropped(): ...
def test_ambiguous_heard_dropped(): ...            # tip→Dip and tip→Tip Press both in recent → []
def test_flag_off_no_match(): ...                  # pooled_match → None with is_enabled patched False

# resolvers
def test_lift_resolve_params_reports_pooled_correction(): ...   # parsed.exercise == heard → name == exercise, nameSource == "pooled_correction", pooledCorrection == {...}
def test_lift_resolve_params_personal_before_pooled(): ...      # same heard in name_corrections → nameSource "user_correction", no pooledCorrection
def test_pooled_pairs_not_in_prompt(): ...                       # prompt built without pooled heard text
def test_v2_reports_pooled_correction(): ...                     # query == heard → source "pooled_correction"
def test_v2_unchanged_without_language(): ...                    # no preferredLanguage → existing behaviour
```

- [ ] **Step 2: Run — expect FAIL**

- [ ] **Step 3: Implement**

Order in `lift_resolve_params`: personal `correction_for` → pooled match on the extracted exercise name → existing branches. In `exercise_resolve_name_v2`: personal `correction_for(query)` → pooled match on `query` → existing flow. Pooled pairs never enter the LLM prompt or the `name_corrections` list.

- [ ] **Step 4: Run — expect PASS; full unit suite passes**

- [ ] **Step 5: Commit** `git commit -m "Serve trusted pooled Siri corrections behind siri_pool_use"`

---

### Task B7: Integration test, docs, backend PR

**Files:**
- Create: `API/functions/tests/test_siri_corrections_review_integration.py`
- Modify: `docs/siri-mishearing-pooling-plan.md` (top note: promotion is by reviewed PR, see the spec)

- [ ] **Step 1: Write the integration test** (`@pytest.mark.integration`, skipped without `ANTHROPIC_API_KEY`)

```python
@pytest.mark.integration
def test_review_keeps_mishearings_and_drops_different_exercises():
    pairs = [
        pair("en", "weighted tricep tip", "Weighted Tricep Dip"),   # keep
        pair("es", "press de banca inclinada", "Press de banca"),    # drop: different exercise (incline)
        pair("de", "Bein Beuger", "Beinbeuger"),                     # keep
        pair("ja", "レッグカール", "レッグプレス"),                    # drop: curl vs press
        pair("ru", "становая тяга", "становая тяга сумо"),            # drop: sumo is a variant
    ]
    verdicts = merge_verdicts(pairs, review_with_claude(pairs, load_config(CONFIG).model))
    assert [verdicts[p.pairId].keep for p in pairs] == [True, False, True, False, False]
```

- [ ] **Step 2: Run** `python -m pytest -m integration tests/test_siri_corrections_review_integration.py -v` — expect PASS (adjust the prompt, not the expectations, if it fails)

- [ ] **Step 3: Full suite** `python -m pytest -m "not integration" -q` — expect all pass

- [ ] **Step 4: Commit and open the backend PR**, with the Owner setup checklist in its body and a note that the iOS PR follows. Base `main`, head `claude/siri-correction-review`.

---

## Part 2 — iOS PR (after the backend PR is merged and deployed)

Branch: `claude/siri-pool-ios` from `main`.

### Task I1: Opt-in setting

**Files:**
- Modify: `Heavier/Data Model/UserPreferences/Settings.swift`
- Modify: `Heavier/View/Screens/Settings/SettingsView.swift`
- Modify: `Heavier/Extensions/Combine/Localizable.xcstrings`
- Test: `OverloadTests/SettingsSiriPoolTests.swift` (new; add to `OverloadTests` target)

**Interfaces:**
- Produces: `Settings.contributeSiriCorrections: Bool` (UserDefaults key `contributeSiriCorrections`, default `false`, persisted in `didSet` like `units`). `Settings.init()` reads `UserDefaults.standard` directly today; add `init(defaults: UserDefaults = .standard)`, use `defaults` for every key read and write, and keep `init()` source-compatible.

- [ ] **Step 1: Failing test**

```swift
@Test func contributeSiriCorrectionsDefaultsOffAndPersists() {
    let defaults = UserDefaults(suiteName: #function)!
    defaults.removePersistentDomain(forName: #function)
    #expect(Settings(defaults: defaults).contributeSiriCorrections == false)
    Settings(defaults: defaults).contributeSiriCorrections = true
    #expect(Settings(defaults: defaults).contributeSiriCorrections == true)
}
```

(Add an `init(defaults: UserDefaults = .standard)` if `Settings` has none; existing callers keep `Settings()` / `.shared`.)

- [ ] **Step 2: Run** — use the `ios-test` agent, or `xcodebuild test -scheme Heavier -only-testing:OverloadTests/SettingsSiriPoolTests` on an available simulator. Expect FAIL.

- [ ] **Step 3: Implement** the property and a "Siri" section in `SettingsView` with a `Toggle` titled "Help improve Siri recognition" and footer "Shares misheard exercise names, without your identity, so Siri understands them for everyone." Both strings in the catalog with comments.

- [ ] **Step 4: Run — expect PASS**

- [ ] **Step 5: Commit** `git commit -m "Add opt-in setting for contributing Siri mishearings"`

---

### Task I2: Send `pool` and `preferredLanguage` on the check, signed in

**Files:**
- Create: `Heavier/Services/AnonymousAuth.swift` (move `authenticatedUid()` out of `AnalysisBackend.swift`; `AnalysisBackend` calls it)
- Modify: `Heavier/Services/SiriExerciseCorrectionService.swift`
- Test: `OverloadTests/SiriExerciseCorrectionServiceTests.swift`

**Interfaces:**
- Produces:
  - `enum AnonymousAuth { static func uid() async throws -> String }`
  - `static func checkPayload(_ check: Check, pool: Bool, preferredLanguage: String) -> [String: Any]` on `SiriExerciseCorrectionService`; `cloudChecker` uses it with `Settings.shared.contributeSiriCorrections` and `Locale.preferredLanguages.first ?? ""`. When `pool` is true it calls `try? await AnonymousAuth.uid()` first; a failure still sends the check.

- [ ] **Step 1: Failing tests**

```swift
@Test func checkPayloadIncludesPoolAndLanguage() {
    let payload = SiriExerciseCorrectionService.checkPayload(check, pool: true, preferredLanguage: "de-DE")
    #expect(payload["pool"] as? Bool == true)
    #expect(payload["preferredLanguage"] as? String == "de-DE")
    #expect(payload["exercise_name"] as? String == check.exerciseName)
}
@Test func checkPayloadPoolOff() {
    #expect(SiriExerciseCorrectionService.checkPayload(check, pool: false, preferredLanguage: "en")["pool"] as? Bool == false)
}
```

- [ ] **Step 2: Run — expect FAIL**
- [ ] **Step 3: Implement** (add `AnonymousAuth.swift` to the `Heavier` target in the project)
- [ ] **Step 4: Run — expect PASS**; Analysis tests still pass
- [ ] **Step 5: Commit** `git commit -m "Send pooling opt-in and language with the Siri mishearing check"`

---

### Task I3: Handle `pooled_correction`

**Files:**
- Modify: `Heavier/Services/SiriExerciseCorrectionService.swift`
- Modify: `Heavier/Intents/RecordLiftIntent/RecordLiftIntent+ResolveExercise.swift`, `RecordLiftIntent.swift`, `RecordLiftIntent+ResolveParamsFromInput.swift`
- Modify: `Heavier/Intents/ExerciseLookupIntent/ExerciseLookupIntent.swift`
- Test: `OverloadTests/SiriExerciseCorrectionServiceTests.swift`

**Interfaces:**
- Consumes: backend B6 contract (`pooled_correction`, `pooledCorrection`, `pooled_suppressed`).
- Produces:
  - `RecordLiftIntent.pooledCorrectionSource = "pooled_correction"`, added to `Constants.highConfidenceSources` and to the token-gate bypass (`isCorrection`).
  - `ParamsResolved.pooledCorrection: PooledCorrection?` where `struct PooledCorrection: Decodable, Equatable { let heard: String; let exercise: String }`.
  - `SiriExerciseCorrectionService.suppressPooled(heardName: String)`, `suppressedPooledNames() -> [String]` (UserDefaults key `SiriExerciseCorrection.pooledSuppressed`, capped by a `Constants.maxSuppressedPooled = 50`, newest kept).
  - Both resolver calls **always** send `pooled_suppressed: suppressedPooledNames()`, even when empty: the server serves pooled pairs only to apps that send the field.
  - On confirm with a pooled match: `saveCorrections(heardNames: [pooled.heard], exerciseName: pooled.exercise)`. On reject (or cancel): `suppressPooled(heardName: pooled.heard)`.

- [ ] **Step 1: Failing tests**

```swift
@Test func suppressedPooledNamesPersistAndDedupe() {
    service.suppressPooled(heardName: "Tricep Tip")
    service.suppressPooled(heardName: "tricep tip")
    #expect(service.suppressedPooledNames() == ["Tricep Tip"])
}
@Test func suppressedPooledNamesCapped() { /* add maxSuppressedPooled + 1 → count == max, oldest gone */ }
@Test func paramsResolvedDecodesPooledCorrection() throws {
    let json = #"{"name":"Weighted Tricep Dip","nameSource":"pooled_correction","pooledCorrection":{"heard":"weighted tricep tip","exercise":"Weighted Tricep Dip"}}"#
    let resolved = try JSONDecoder().decode(RecordLiftIntent.ParamsResolved.self, from: Data(json.utf8))
    #expect(resolved.pooledCorrection == .init(heard: "weighted tricep tip", exercise: "Weighted Tricep Dip"))
}
```

- [ ] **Step 2: Run — expect FAIL**
- [ ] **Step 3: Implement** (ExerciseLookupIntent treats `pooled_correction` like `user_correction` and sends `pooled_suppressed`)
- [ ] **Step 4: Run — expect PASS; full iOS suite via the `ios-test` agent**
- [ ] **Step 5: Commit and open the iOS PR** (base `main`), noting it needs the backend PR deployed.

---

## End-to-end check (owner, after both PRs)

1. Turn on "Help improve Siri recognition"; mishear an exercise via Siri and retry until it records.
2. `gh workflow run siri-corrections-review.yml -f dry_run=true` → the pair appears in the log.
3. `gh workflow run siri-corrections-review.yml` → PR opens; merge it → apply run marks it `trusted`.
4. Set `siri_pool_use` = true; after ≤10 minutes, the misheard name resolves directly.
