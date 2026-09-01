---
name: preview-release
description: Create a GitHub prerelease on the current branch with a new preview- prefixed tag
disable-model-invocation: true
allowed-tools: Bash(git *) Bash(gh *)
argument-hint: "[release-notes]"
---

# Preview Release

Creates a GitHub release (marked as a prerelease) targeting the **current branch**, with a new tag prefixed `preview-`.

## Usage

```
/preview-release [optional release notes]
```

---

## Steps

### 1. Check the working tree and branch

```bash
git status --porcelain
git rev-parse --abbrev-ref HEAD
```

- Call the current branch `BRANCH`.
- If `BRANCH` is `main`, ask the user to confirm before continuing — preview releases are normally cut from a feature branch.
- If there are uncommitted changes, tell the user and ask whether to continue anyway. The release is cut from the commit on the remote, so uncommitted work will **not** be included.

### 2. Push the branch so the remote has the commit

```bash
git push -u origin {BRANCH}
```

If the push fails due to a network error, retry up to 4 times with exponential backoff (2s, 4s, 8s, 16s).

### 3. Determine the tag name

Read `MARKETING_VERSION` from `Heavier.xcodeproj/project.pbxproj` — call it `VERSION` (e.g. `1.42.0`).

The tag is:

```
preview-{VERSION}-{YYYYMMDD}-{HHMM}
```

using the current UTC time, e.g. `preview-1.42.0-20260901-1430`.

Check the tag does not already exist (locally or on the remote):

```bash
git tag --list 'preview-*'
git ls-remote --tags origin 'preview-*'
```

If the name is taken, append a numeric suffix (`-2`, `-3`, …) until it is free.

### 4. Create the release

Use the short SHA of the current commit and `$ARGUMENTS` (if given) for the notes. If no notes were provided, generate them from the commits on this branch that are not on `main`:

```bash
git log --oneline origin/main..HEAD
```

Create the release with `gh`, which creates the tag on the current branch's HEAD:

```bash
gh release create {TAG} \
  --target {BRANCH} \
  --title "{TAG}" \
  --prerelease \
  --notes "{NOTES}"
```

Notes:
- `--prerelease` is required — preview releases must never be published as latest.
- `--target {BRANCH}` ensures the tag is created on the current branch's HEAD, not on the default branch.

### 5. Confirm and summarise

Tell the user:
- The tag `{TAG}` that was created and the branch/commit it points at
- That the release is marked as a prerelease
- The release URL printed by `gh release create`
