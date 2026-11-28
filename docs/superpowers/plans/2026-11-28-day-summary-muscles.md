# Day Summary Muscle Tagging, Backend (PR 2, part 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a callable cloud function, `exercise_resolve_muscles`, that names an exercise's primary muscles as fixed, language-neutral codes.

**Architecture:** One module modeled on `exercise_resolve_movement_type.py`. Claude Haiku answers with a list of codes; code keeps only approved ones before anything leaves the server.

**Tech Stack:** Python, Firebase callable functions, pydantic-ai, pytest.

**Spec:** `docs/superpowers/specs/2026-11-27-day-summary-header-design.md` (the "PR 2" section, "Muscle codes" and "Backend").

**Not in this plan:** Core Data model v12, app backfill, the `Muscle` enum, muscle chips, and `WorkoutSummaryView`.

## Global Constraints

- Codes, exactly: `chest, front_delts, side_delts, rear_delts, triceps, biceps, forearms, lats, upper_back, traps, lower_back, abs, obliques, quads, hamstrings, glutes, adductors, abductors, calves`.
- No English word matching. The input can be in any language; the prompt says so and shows several languages and scripts. Exercise names are not translated.
- No magic numbers. Use a `Constants` class with comments.
- Test cases don't reuse the prompt's example exercises, so a pass can't come from copying an example.
- Nothing is deployed, pushed, or opened as a PR. Merging to `main` deploys functions (`.github/workflows/deploy-firebase.yml`).
- Run tests from the worktree's `API/functions` with the shared venv: `PYTHONDONTWRITEBYTECODE=1 <repo>/API/.venv/bin/python -m pytest`.

## Contract

- Request: `{ "query": <exercise name, any language>, "preferredLanguage": <optional BCP-47 tag> }`.
- Response: `{ "muscles": [code, ...] }`, most involved first, at most four, no duplicates.
- A recognised exercise gets one to four codes. `[]` means none could be named (not an exercise, or no approved code came back). The app must treat `[]` as "unknown", never as "works no muscles".
- `query` missing, not a string, blank, or longer than `Constants.MAX_QUERY_LENGTH`: `INVALID_ARGUMENT`.
- A model failure raises, as in the movement type function, so the app can retry later instead of storing a wrong answer.

## Decision

The spec leaves Jev or Claude to the builder. This ships Claude only: no `TYPESAFE_API_KEY` is available here, so a Jev path and its threshold could not be tried against the real model, and the `jev` flag would route real users to it. Adding a Jev path later doesn't change the contract.

---

### Task 1: `exercise_resolve_muscles`

**Files:**
- Create: `API/functions/exercise_resolve_muscles.py`
- Create: `API/functions/tests/test_exercise_resolve_muscles.py`
- Modify: `API/functions/main.py`

**Interfaces:**
- Produces: `MUSCLES: tuple[str, ...]`, `resolve_muscles(query: str, preferred_language: str = "") -> dict`, and the callable `exercise_resolve_muscles`.

- [ ] **Step 1: Write the failing tests.** Drive the real agent with pydantic-ai's offline models:
  - the codes match the spec's list exactly;
  - valid codes pass through in order, as `{"muscles": [...]}`;
  - codes outside the list (translated names, wrong case, invented muscles) are dropped;
  - duplicates are removed, then at most four are kept;
  - nothing valid gives `[]`;
  - output of the wrong shape raises;
  - a non-English name reaches the model unchanged, and the prompt lists every code;
  - the callable rejects a bad `query` and passes a good one on, trimmed.
- [ ] **Step 2: Run them.** Expect an import failure.
- [ ] **Step 3: Implement** the module and register it in `main.py`.
- [ ] **Step 4: Run the new tests, then the whole unit suite** (`-m "not integration"`). Expect no failures.
- [ ] **Step 5: Commit** with "Add exercise_resolve_muscles callable".

### Task 2: Integration tests against the real model

**Files:**
- Create: `API/functions/tests/test_exercise_resolve_muscles_integration.py` (the `_integration.py` suffix is what CI runs)

- [ ] **Step 1: Write the cases.** Each names muscles that must appear and checks the shape (one to four approved codes, no duplicates):
  - `Sentadilla` (es), `Kniebeuge` (de), `スクワット` (ja): `quads`
  - `жим лёжа` (ru): `chest`
  - `Peso muerto rumano` (es): `hamstrings`; `핵 어브덕션` machine (ko): `abductors`
  - text that is not an exercise: `[]`
- [ ] **Step 2: Run** `pytest -m integration` on the new file, then the whole integration suite.
- [ ] **Step 3: Check the tests can fail:** break the code filter or the expected code once and see the right assertion fail.
- [ ] **Step 4: Commit** with "Test muscle tagging with non-English exercise names".

## Review Focus

1. **A code the app doesn't know** must never reach it, whatever the model returns.
2. **`[]` versus a failure:** `[]` is an answer; a model or network error is raised.
3. **Non-English input** is passed through untouched and answered with the same fixed codes.
