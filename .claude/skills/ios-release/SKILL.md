---
name: ios-release
description: Create complete iOS release with translated notes, branch, tag, and App Store Connect upload
disable-model-invocation: true
allowed-tools: Bash(git *) Bash(bundle exec fastlane *) Bash(ruby fastlane/scripts/update_app_clip_experience.rb *) Bash(bundle exec ruby fastlane/scripts/update_app_clip_experience.rb *) Read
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

```bash
git tag release-{RELEASE_VERSION}
git push origin release-{RELEASE_VERSION}
```

### 7. Upload release notes to App Store Connect

Read App Store Connect credentials from `~/.claude/settings.json`:

```json
{
  "ios": {
    "asc_key_id": "ABC123XYZ",
    "asc_issuer_id": "12345678-1234-1234-1234-123456789012",
    "asc_key_filepath": "/Users/username/.appstoreconnect/AuthKey_ABC123XYZ.p8"
  }
}
```

Then run the fastlane lane with these credentials as parameters:

```bash
bundle exec fastlane upload_release_notes \
  version:{RELEASE_VERSION} \
  asc_key_id:{ASC_KEY_ID from settings.json} \
  asc_issuer_id:{ASC_ISSUER_ID from settings.json} \
  asc_key_filepath:{ASC_KEY_FILEPATH from settings.json}
```

**Note:** If credentials are not found in `~/.claude/settings.json`, inform the user that they need to set up their App Store Connect API credentials in that file.

### 8. Update the default App Clip experience

Push the localized App Clip subtitles in `fastlane/app_clip_metadata/{locale}/subtitle.txt` to App Store Connect using the same credentials. Read `app_identifier` from `fastlane/Appfile` and use it as `BUNDLE_ID`.

First do a dry run so the user can see which locales will change:

```bash
ruby fastlane/scripts/update_app_clip_experience.rb \
  --bundle-id {BUNDLE_ID} \
  --version {RELEASE_VERSION} \
  --key-id {ASC_KEY_ID from settings.json} \
  --issuer-id {ASC_ISSUER_ID from settings.json} \
  --key-filepath {ASC_KEY_FILEPATH from settings.json} \
  --dry-run
```

If the dry run shows any changes, run it again without `--dry-run` to apply them. If it reports "unchanged" for every locale, skip the apply step.

If the dry run warns that no default experience is tied to `{RELEASE_VERSION}`, stop and ask the user to verify the App Clip experience in App Store Connect before applying — do not write blind.

### 9. Confirm and summarise

Tell the user:
- The release branch `release-{RELEASE_VERSION}` has been pushed
- The tag `release-{RELEASE_VERSION}` was pushed, triggering the minor-version bump on `main`
- Release notes in 10 languages have been uploaded to App Store Connect
- The default App Clip experience subtitles have been synced (or were already up to date)
- The App Store Connect version `{RELEASE_VERSION}` is ready to receive a build
