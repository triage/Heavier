---
name: ios-release
description: Create complete iOS release with translated notes, branch, tag, and App Store Connect upload
disable-model-invocation: true
allowed-tools: Bash(git *) Bash(bundle exec fastlane *)
argument-hint: "[release-notes-in-english]"
---

# iOS Release

Creates a complete iOS release: branch, translated App Store release notes, version bump, and App Store Connect version.

## Usage

```
/ios-release [release notes in English]
```

If release notes are provided as `$ARGUMENTS`, use them directly.
If not provided, ask the user for release notes in English before proceeding.

## Running it in GitHub Actions instead

`.github/workflows/ios-release.yml` runs these same steps in CI, so no local
App Store Connect credentials are needed. Use it when you are in a cloud
session, or when the user asks to "trigger a release". It takes only the
English notes. Use the first command that works:

```bash
# Actions API
gh workflow run ios-release.yml --ref main -f release_notes="$ENGLISH_NOTES"
# Works even where the Actions API is blocked (e.g. Claude Code cloud sessions)
gh api -X POST repos/{owner}/{repo}/dispatches \
  -f event_type=ios-release \
  -f "client_payload[release_notes]=$ENGLISH_NOTES"
```

Confirm the notes with the user before triggering: the workflow pushes the
branch and tag, bumps `main` and uploads to App Store Connect. The release is
cut from `main`, so anything not yet merged is not included.

---

## Steps

### 1. Read the current version

Read `Heavier.xcodeproj/project.pbxproj` and extract the value of `MARKETING_VERSION`. This is the version being released (e.g. `1.34.0`). Call it `RELEASE_VERSION`.

### 2. Get release notes

Use `$ARGUMENTS` as the English release notes if provided. Otherwise ask:

> What are the release notes for this version? (Write them in English — I'll translate them.)

Store them as `ENGLISH_NOTES`.

### 3. Translate release notes

Translate `ENGLISH_NOTES` into the following languages. Keep the tone consistent with the original — concise, user-facing App Store copy.

| Language   | Locale code | Notes                                |
|------------|-------------|--------------------------------------|
| German     | `de-DE`     |                                      |
| Spanish    | `es-ES`     |                                      |
| French     | `fr-FR`     |                                      |
| Italian    | `it`        |                                      |
| Japanese   | `ja`        |                                      |
| Korean     | `ko`        |                                      |
| Portuguese | `pt-PT`     | European Portuguese                  |
| Romanian   | `ro`        |                                      |
| Swedish    | `sv`        |                                      |

### 4. Write release notes to fastlane metadata

Write the translated notes (and the English original) to the appropriate files. For each locale, write to `fastlane/metadata/{locale}/release_notes.txt`.

Files to write:

- `fastlane/metadata/en-US/release_notes.txt` — English (original)
- `fastlane/metadata/de-DE/release_notes.txt` — German
- `fastlane/metadata/es-ES/release_notes.txt` — Spanish
- `fastlane/metadata/fr-FR/release_notes.txt` — French
- `fastlane/metadata/it/release_notes.txt` — Italian
- `fastlane/metadata/ja/release_notes.txt` — Japanese
- `fastlane/metadata/ko/release_notes.txt` — Korean
- `fastlane/metadata/pt-PT/release_notes.txt` — Portuguese
- `fastlane/metadata/ro/release_notes.txt` — Romanian
- `fastlane/metadata/sv/release_notes.txt` — Swedish

### 5. Create and push the release branch

```bash
git checkout main
git pull origin main
git checkout -b release-{RELEASE_VERSION}
git add fastlane/metadata/
git commit -m "Add release notes for {RELEASE_VERSION}"
git push -u origin release-{RELEASE_VERSION}
```

### 6. Push the release tag

This triggers the `bump-ios-version` GitHub Actions workflow, which bumps the minor version on `main`.

```bash
git tag release-{RELEASE_VERSION}
git push origin release-{RELEASE_VERSION}
```

### 7. Upload release notes to App Store Connect

Read App Store Connect credentials from the `env` block of `~/.claude/settings.json`:

```json
{
  "env": {
    "ASC_KEY_ID": "ABC123XYZ",
    "ASC_ISSUER_ID": "12345678-1234-1234-1234-123456789012",
    "ASC_KEY_FILEPATH": "~/.apple/AuthKey_ABC123XYZ.p8"
  }
}
```

These are already exported into the shell environment, so just run:

```bash
bundle exec fastlane upload_release_notes \
  version:{RELEASE_VERSION} \
  asc_key_id:$ASC_KEY_ID \
  asc_issuer_id:$ASC_ISSUER_ID \
  asc_key_filepath:$ASC_KEY_FILEPATH
```

**Note:** If these env vars are not found in `~/.claude/settings.json`, inform the user that they need to set up their App Store Connect API credentials there.

### 8. Confirm and summarise

Tell the user:
- The release branch `release-{RELEASE_VERSION}` has been pushed
- The tag `release-{RELEASE_VERSION}` was pushed, triggering the minor-version bump on `main`
- Release notes in 10 languages have been uploaded to App Store Connect
- The App Store Connect version `{RELEASE_VERSION}` is ready to receive a build
