---
name: rebuild-release
description: Push a new release-<version>-<build> tag on an existing release-<version> branch so Xcode Cloud builds the release again. Use when Xcode Cloud didn't create a release build, or a release build failed and needs another run.
argument-hint: "[version, e.g. 1.49.0; default: newest release branch]"
---

# Rebuild Release

Xcode Cloud builds a release when a `release-*` tag is pushed. When it missed
one (no build appeared, or the build failed and a fix went onto the release
branch), push another tag on the release branch, named
`release-<version>-<build>`, e.g. `release-1.49.0-2`.

The tag is pushed by `.github/workflows/rebuild-release.yml`, not by you
directly. **Never `git push` a `release-*` tag yourself**: a tag pushed with
anything but the workflow's `GITHUB_TOKEN` starts `bump-ios-version.yml`, which
bumps the version on `main` a second time.

## Steps

### 1. Pick the version and see what's there

```bash
git fetch origin --tags --force
git ls-remote --heads origin 'release-*' | sed 's#.*refs/heads/##' | sort -V | tail -n 5
```

`VERSION` is `$ARGUMENTS` if given, otherwise the newest `release-X.Y.Z`
branch. If `release-{VERSION}` doesn't exist as a branch, stop: only a version
that has been released can be rebuilt (to release a new version, use
`prepare-release`).

Show the user what will be built and what was tagged before:

```bash
git ls-remote origin "refs/heads/release-{VERSION}"
git ls-remote --tags origin "release-{VERSION}*"
git log --oneline -5 "origin/release-{VERSION}" 2>/dev/null || \
  (git fetch origin "release-{VERSION}" && git log --oneline -5 FETCH_HEAD)
```

The build number is one more than the highest existing
`release-{VERSION}-<n>` tag, starting at 2 (the plain `release-{VERSION}` tag is
build 1). Tell the user the tag that will be pushed
(`release-{VERSION}-{BUILD}`) and the commit it will point at (the branch tip),
and note if the tip has commits that the previous tag didn't.

### 2. Start the workflow

```bash
gh api -X POST "repos/{owner}/{repo}/dispatches" \
  -f event_type=release-rebuild \
  -F "client_payload[version]={VERSION}"
```

(Outside a cloud session, `gh workflow run rebuild-release.yml -f version={VERSION}`
does the same.) A `204` with no output means it was accepted. A `repository_dispatch`
only runs workflows that are on `main`: if no tag appears, check that
`.github/workflows/rebuild-release.yml` is on `main`.

### 3. Confirm the tag

The run takes under a minute. Check for the tag, a few times if needed (use the
Monitor tool with an until-loop rather than `sleep`):

```bash
git ls-remote --tags origin "release-{VERSION}-*"
```

### 4. Hand over

Tell the user the tag that was pushed and its commit, and that Xcode Cloud
should start a build for it within a few minutes. If no build appears, the
workflow's start condition in App Store Connect (Xcode Cloud → the workflow →
Start Conditions → Tag Changes) must match `release-` tags; you can't see or
change it from here.
