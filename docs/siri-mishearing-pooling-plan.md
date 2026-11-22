# Pooling Siri Mishearings Across Users — Plan

> **Update (2026-11-22):** promotion is now by a human-reviewed pull request, not the automatic
> thresholds under "Trust" below. See `docs/superpowers/specs/2026-11-22-siri-correction-review-design.md`.

## Context

Each device now learns its own Siri mishearings: after a confirmed Siri recording,
`exercise_name_correction_check` asks Jev which of the user's failed attempts from the previous
five minutes were mishearings ("drag curl" for "Leg Curl"). Confirmed pairs are stored on the
device as `ExerciseNameCorrection` (Core Data) and sent as `name_corrections` with later Siri
requests. Nothing is stored on the server.

Siri mishears the same exercises the same way for many people. A pair that dozens of users have
independently confirmed could help a new user on their **first** mishearing, instead of after
they've retried their way to a correction of their own. This plan covers collecting confirmed
pairs across users, deciding when a pair is trustworthy, and feeding trusted pairs into the
resolvers.

**Not in scope:** syncing one user's own corrections between their devices. That's iCloud/CloudKit's
job, and the app doesn't currently have the iCloud entitlement (see "Related: iCloud sync" below).

---

## Principles

1. **Personal beats pooled.** A user's own corrections always win. Pooled pairs are only a hint.
2. **Never hijack a real exercise.** A pooled pair is only used when the heard name isn't an
   exercise the user has lifts for, which is the same rule the per-user path uses.
3. **Only shared names, never personal ones.** Exercise names and transcripts are user content.
   A pair is only pooled when its *target* is a name from the shared exercise vocabulary, and it's
   only used once enough distinct users have confirmed it that it can't identify any one of them.
4. **Language-specific.** Mishearings depend on the language Siri is recognising, so pairs are
   kept per language. The language is used only as a partition key. Nothing else is inferred from it.
5. **Collect first, use later.** Ship collection in shadow mode, look at the data, then turn on use.

---

## Data flow

```
 Device                               Cloud
 ──────                               ─────
 confirmed recording
   │  exercise_name_correction_check ─► Jev judges each attempt
   │  (+ preferredLanguage, auth)        │
   │                                     ├─► response to device (as today)
   │                                     └─► if pooling allowed: record contribution(s)
   │                                             siri_mishearings/{lang}/pairs/{pairId}
   │
 user rejects an applied correction
   │  exercise_name_correction_reject ─► record rejection on the pair
   │
 later Siri request
   │  lift_resolve_params / exercise_resolve_name_v2
   │  (+ preferredLanguage, recent_exercises, name_corrections)
   │                                     └─► add trusted pooled pairs whose target is in the
   │                                         user's recent_exercises, below personal ones
```

No new call is needed for collection: `exercise_name_correction_check` already has every
confirmed pair at the moment it's judged. It only needs `preferredLanguage` (the app already sends
it to the other functions) and the caller's Firebase Auth uid (anonymous sign-in already exists for
history analysis).

---

## Storage (Firestore)

`siri_mishearings/{language}/pairs/{pairId}`

| Field | Meaning |
|---|---|
| `heard` | Normalised heard name (whitespace-collapsed, case-folded) |
| `exercise` | Canonical vocabulary name the pair maps to |
| `confirmations` | Distinct contributors who confirmed it |
| `rejections` | Distinct contributors who rejected it after it was applied |
| `firstSeen`, `lastSeen` | Timestamps |
| `status` | `collecting` · `trusted` · `blocked` |

- `pairId` = hash of `(heard, exercise)` so concurrent writes for the same pair hit one document.
- Distinct-contributor counting uses
  `siri_mishearings/{language}/pairs/{pairId}/contributors/{contributorKey}`, where
  `contributorKey = HMAC(secret, uid)`. The raw uid is never stored, and a contributor counts once
  per pair no matter how often they confirm it. Contributor documents have a Firestore TTL
  (e.g. 180 days). After that only the aggregate counts remain.
- Writes go through a transaction: create the contributor doc if absent, then increment the count.

### What qualifies for pooling

A confirmed pair is recorded only when **all** hold:

- The target exercise is in the shared vocabulary (`vocabulary_get_exercises()`), compared
  case-insensitively. Custom names the user typed never leave the device through this path.
  - Caveat: `exercise_add_name` already adds user-created names to that same vocabulary, so
    "in the vocabulary" doesn't by itself mean "not personal". Either pool only against a curated
    subset (a `curated: true` list, or the original seed list), or treat the distinct-user
    threshold as the protection. **Decision needed:** see open questions.
- `heard` is ≤ 100 characters and isn't identical to the target.
- The user hasn't opted out (see Consent).

---

## Trust: when a pair becomes usable

A scheduled function (daily, or on write via a Firestore trigger) promotes pairs:

- `collecting → trusted` when `confirmations ≥ 5` distinct users **and**
  `rejections / (confirmations + rejections) < 0.2` **and** a fresh Jev check of the bare pair
  ("is `heard` a plausible Siri mishearing of `exercise` in this language?") clears the same 0.7
  threshold used per user. All numbers are starting points, to tune on shadow data.
- `trusted → blocked` when the rejection rate crosses the limit, or manually.
- `blocked` is sticky until manually cleared.

The per-language trusted set is small (hundreds of pairs, not thousands), so the resolvers load it
as one cached read per function instance with a TTL. That's the same pattern as `feature_flags.py`,
so a Siri request never waits on Firestore.

---

## Using pooled pairs

In `lift_resolve_params` and `exercise_resolve_name_v2`:

1. Load the trusted pairs for the request's `preferredLanguage`.
2. Keep only pairs whose `exercise` is in the request's `recent_exercises` (or second-round-trip
   candidates). That restricts hints to exercises this user actually has. It also bounds the
   prompt size and avoids steering someone toward an exercise they've never logged.
3. Drop any pair whose `heard` the user already has a personal correction for.
4. Add them to the prompt in a separate, lower-priority section ("other users' common
   mishearings"). Exact matches resolve directly only if the user has no lifts for the heard name.
   The client already enforces that by only swapping when the matched exercise has 0 lifts, and
   the cloud gets the same signal via a new optional `zero_lift_names` field, or by restricting
   the direct match to heard names not in `recent_exercises`.
5. Report a distinct source, `pooled_correction`, so the client and analytics can tell personal
   corrections from pooled ones. The client treats it like `user_correction` (high confidence).

When a pooled correction is applied and the user **rejects** the confirmation, the app calls
`exercise_name_correction_reject` with the pair and the language. That counts toward
`rejections`. The app also stores a local "don't apply this pooled pair" marker, so the same
user isn't shown it again.

When a pooled correction is applied and the user **confirms**, the device saves it as their own
`ExerciseNameCorrection`, so it moves to the personal tier.

---

## Consent and privacy

- **Disclosure:** the privacy policy needs a line about anonymously contributing Siri
  mishearings to improve recognition for everyone.
- **Control:** a Settings toggle, "Help improve Siri recognition", sent as a `pool` boolean on
  `exercise_name_correction_check`. The server only records contributions when it's true.
  **Opt-in vs. opt-out is a product/legal decision.** See open questions.
- **Minimisation:** no uid, device id, lift data, or weights are stored with a pair. Only the two
  names, the language, counts and timestamps.
- **k-anonymity:** a pair isn't used for anyone until 5+ distinct users confirmed it, so a pair
  only one person produces never reaches another user.
- **Deletion:** aggregate counts aren't linkable to a user once contributor docs expire. Before
  that, a deletion request can remove that user's contributor docs, since the HMAC is recomputable
  from their uid, and decrement the counts.

---

## Abuse

Without protection, a script could confirm a bad pair from many fake anonymous accounts.

- Enable **Firebase App Check** (App Attest on iOS) on the pooling endpoints. Not used anywhere in
  the project yet.
- Cap contributions per uid per day (e.g. 20) in the transaction.
- The promotion-time Jev check and the rejection signal catch nonsense pairs that slip through.
- Admin tooling: a devtools script to list top pairs per language and block one.

---

## Rollout

| Phase | What | Flag |
|---|---|---|
| 1. Collect (shadow) | `exercise_name_correction_check` records contributions; nothing reads them. Ship the Settings toggle and the policy update with it. | Remote Config `mishearing_pool_collect` |
| 2. Review | After ~4 weeks, list the top pairs per language. Check precision by hand, tune thresholds. | — |
| 3. Use (partial) | Resolvers include trusted pooled pairs for a % of requests. Measure confirm vs. reject rate on `pooled_correction`. | `mishearing_pool_use` (percentage) |
| 4. Use (all) | Full rollout once the rejection rate is acceptable. | — |

Metrics, through the existing usage logging and Logfire:
- pairs collected per language
- pairs trusted
- pooled corrections applied
- pooled correction confirm/reject rate
- Siri retries per recorded lift, before vs. after (the outcome we actually care about)

---

## Work breakdown

**Backend**
1. `exercise_name_correction_check`: accept `preferredLanguage` and `pool`; when allowed,
   transactionally record contributions for qualifying pairs (behind the collect flag).
2. New `exercise_name_correction_reject` callable.
3. Promotion job (scheduled function) with the Jev re-check.
4. Cached trusted-pair loader; integrate into both resolvers behind the use flag; new
   `pooled_correction` source.
5. Firestore rules (server-only access), TTL policy on contributor docs, App Check enforcement.
6. Unit tests (transaction counting, thresholds, filtering to `recent_exercises`) and integration
   tests with non-English pairs.

**iOS**
1. Settings toggle and `pool` flag on the check request; send `preferredLanguage`.
2. Handle the `pooled_correction` source; on reject, call the reject endpoint and store a local
   suppression; on confirm, save it as a personal correction.
3. App Check (App Attest) setup.

**Other:** privacy policy text; a devtools script for reviewing and blocking pairs.

---

## Open questions

1. **Opt-in or opt-out** for contributing? This determines how much data phase 1 collects.
2. **Which targets can be pooled:** any vocabulary name (which includes user-added names via
   `exercise_add_name`), or only a curated list?
3. **Thresholds:** start at 5 distinct users / 20% rejection rate, or more conservative?
4. **Language key:** the app's `preferredLanguage` is the best proxy available for Siri's
   recognition language. Is that good enough, or should the intent report Siri's locale if
   available?

---

## Related: iCloud sync of personal corrections

`PersistenceController` uses `NSPersistentCloudKitContainer`, but neither app's entitlements
include iCloud/CloudKit, so Core Data currently stays on the device. `ExerciseNameCorrection` is
modelled to CloudKit's rules (optional attributes, inverse relationship), so it syncs along with
exercises and lifts if the iCloud entitlement is ever added. That's a separate decision with its
own migration testing.
