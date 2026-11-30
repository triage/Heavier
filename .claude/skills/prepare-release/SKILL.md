---
name: prepare-release
description: Draft the App Store "What's New" notes for the next iOS release from the commits since the last release, translate them, and open the release-notes PR. Merging that PR starts the release. Use when the user asks to prepare a release, prepare release notes, or cut/trigger a release.
argument-hint: "[optional notes or guidance in English]"
---

# Prepare Release

Prepares the next iOS release as a pull request that changes only the release
notes. **Merging the PR is the approval and starts the release**:
`.github/workflows/ios-release.yml` runs on the push to `main`, pushes the
`release-<version>` branch and tag (Xcode Cloud builds from there), bumps the
version on `main`, and creates the version in App Store Connect with these
notes as its "What's New" text.

Never merge the PR yourself, and never start the workflow by hand to get around
the review. The user approves by merging.

## Steps

### 1. Find the version and the previous release

```bash
git fetch origin main --tags
git show origin/main:Heavier.xcodeproj/project.pbxproj | grep -m 1 'MARKETING_VERSION'
git tag -l 'release-[0-9]*' --sort=-v:refname | head -n 1
```

`MARKETING_VERSION` on `main` is the version being released; call it `VERSION`.
The newest `release-<number>` tag is `PREVIOUS_TAG`. If `release-{VERSION}`
already exists as a branch or tag on origin, stop and tell the user: that
version has already been released.

### 2. Draft the English notes

List what changed since the last release:

```bash
git log --no-merges --oneline {PREVIOUS_TAG}..origin/main
```

Read the PR descriptions or diffs where a title doesn't make the user-facing
effect clear. Keep only changes a user would notice; leave out backend-only,
CI, tests, refactors and tooling. Fold small fixes into one line such as "Bug
fixes and improvements."

Match the tone and format of the previous notes:

```bash
git show {PREVIOUS_TAG}:fastlane/metadata/en-US/release_notes.txt
```

If the user gave notes or guidance as `$ARGUMENTS`, start from those.

Show the draft to the user, along with which commits each line came from, and
call out anything you inferred rather than verified. Revise until they approve
the English text.

### 3. Translate

Translate the approved notes into every language in the table in step 3 of
`.claude/skills/ios-release/SKILL.md` (de-DE, es-ES, fr-FR, it, ja, ko, pt-PT,
ro, sv). Keep the tone, line breaks and list formatting of the English: concise,
user-facing App Store copy.

Write the English to `fastlane/metadata/en-US/release_notes.txt` and each
translation to `fastlane/metadata/{locale}/release_notes.txt`, with only the
notes in each file. Every one of the 10 files must change: the release workflow
refuses to run if any locale's notes are the same as at the previous release.

### 4. Open the release-notes PR

Branch from the latest `main`. Use `release-notes/{VERSION}` as the branch name,
unless the environment requires a specific branch (e.g. a Claude Code cloud
session's development branch), in which case use that. Do not name it
`release-*`: that name belongs to the release branch the workflow creates.

```bash
git switch -c release-notes/{VERSION} origin/main
git add fastlane/metadata/*/release_notes.txt
git commit -m "Release notes for {VERSION}"
git push -u origin release-notes/{VERSION}
```

The commit must change only the release-notes files.

Open the PR with `gh api` (works where `gh pr` doesn't, e.g. cloud sessions):

```bash
gh api repos/{owner}/{repo}/pulls \
  -f base=main -f head=release-notes/{VERSION} \
  -f title="Release notes for {VERSION}" \
  -F body=@{body-file}
```

The body should contain the English notes, the list of commits they cover, and
this line: **Merging this PR releases {VERSION}**: it pushes `release-{VERSION}`,
bumps `main` and creates {VERSION} in App Store Connect with these notes.

### 5. Hand over

Give the user the PR link and tell them:
- Review the English and the translations in the PR diff, and edit them there
  or ask for changes.
- Merging the PR starts the release. Nothing is released before then.
- The run appears under Actions → "iOS Release". If only the App Store Connect
  upload fails, "Re-run failed jobs" retries just that step.
