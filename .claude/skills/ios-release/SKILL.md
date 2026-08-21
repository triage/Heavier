---
name: ios-release
description: Create complete iOS release with translated notes, branch, tag, and App Store Connect upload
disable-model-invocation: true
allowed-tools: Bash(git *) Bash(bundle exec fastlane *) Bash(env)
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

The tag and the release branch share the same name, so the unqualified push fails with
`error: src refspec release-{RELEASE_VERSION} matches more than one`. Push the fully-qualified
tag ref instead:

```bash
git tag release-{RELEASE_VERSION}
git push origin refs/tags/release-{RELEASE_VERSION}
```

Confirm the tag reached the remote before moving on:

```bash
git ls-remote --tags origin release-{RELEASE_VERSION}
```

### 7. Upload release notes to App Store Connect

App Store Connect credentials live in the `env` block of `~/.claude/settings.json`, which exports them
as environment variables. There is no `ios` block — do not look for one.

```json
{
  "env": {
    "ASC_KEY_ID": "ABC123XYZ",
    "ASC_ISSUER_ID": "12345678-1234-1234-1234-123456789012",
    "ASC_KEY_FILEPATH": "~/.apple/AuthKey_ABC123XYZ.p8"
  }
}
```

Read them straight from the environment:

```bash
env | grep -E '^ASC_'
```

`ASC_KEY_FILEPATH` contains a literal `~`, which is **not** expanded when substituted into an argument
value. Expand it to `$HOME` or the lane will fail to find the key file:

```bash
bundle exec fastlane upload_release_notes \
  version:{RELEASE_VERSION} \
  asc_key_id:$ASC_KEY_ID \
  asc_issuer_id:$ASC_ISSUER_ID \
  asc_key_filepath:${ASC_KEY_FILEPATH/#\~/$HOME} > /tmp/asc_upload.log 2>&1
echo "EXIT CODE: $?"
```

Redirect to a log file. fastlane prints a long "new release available" changelog banner after every run,
which pushes the actual result off the end of `tail` and makes a successful upload look inconclusive.
Check the exit code and grep the log instead:

```bash
grep -aE 'Uploading metadata|finished successfully|error|fail' /tmp/asc_upload.log
```

A successful run exits `0`, logs `Uploading metadata to App Store Connect for localized version` once per
locale (10 total), and ends with `fastlane.tools finished successfully`.

**Note:** If the `ASC_*` variables are not set, tell the user to add their App Store Connect API
credentials to the `env` block of `~/.claude/settings.json`.

### 8. Confirm and summarise

Tell the user:
- The release branch `release-{RELEASE_VERSION}` has been pushed
- The tag `release-{RELEASE_VERSION}` was pushed, triggering the minor-version bump on `main`
- Release notes in 10 languages have been uploaded to App Store Connect
- The App Store Connect version `{RELEASE_VERSION}` is ready to receive a build
