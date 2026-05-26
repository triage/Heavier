---
name: update-app-clip-experience
description: Update the default App Clip experience localizations (subtitles) in App Store Connect
disable-model-invocation: true
allowed-tools: Bash(ruby fastlane/scripts/update_app_clip_experience.rb *), Bash(bundle exec ruby fastlane/scripts/update_app_clip_experience.rb *), Read
argument-hint: "[version]"
---

# Update Default App Clip Experience

Pushes the subtitles in `fastlane/app_clip_metadata/{locale}/subtitle.txt` to
App Store Connect for the default App Clip experience tied to a given version.

The fastlane `deliver` action does not support App Clip metadata, so this skill
talks to the App Store Connect API directly via
`fastlane/scripts/update_app_clip_experience.rb`.

## Usage

```
/update-app-clip-experience [version]
```

If `$ARGUMENTS` is supplied use it as the version, otherwise ask the user.

---

## Steps

### 1. Get the version number

Use `$ARGUMENTS` if provided. Otherwise ask:

> Which version's default App Clip experience should I update? (e.g., 1.34.0)

Store as `VERSION`.

### 2. Read App Store Connect credentials

Read `~/.claude/settings.json` and pull out:

```json
{
  "ios": {
    "asc_key_id": "ABC123XYZ",
    "asc_issuer_id": "12345678-1234-1234-1234-123456789012",
    "asc_key_filepath": "/Users/username/.appstoreconnect/AuthKey_ABC123XYZ.p8"
  }
}
```

If any are missing, stop and tell the user to add them under the `ios` key.

### 3. Read the app bundle identifier

Read `fastlane/Appfile` and extract `app_identifier` to use as `BUNDLE_ID`.
If it isn't present, ask the user for the App Clip's parent app bundle id.

### 4. Preview the change (dry run)

Run with `--dry-run` first so the user can see which locales will change:

```bash
ruby fastlane/scripts/update_app_clip_experience.rb \
  --bundle-id {BUNDLE_ID} \
  --version {VERSION} \
  --key-id {asc_key_id} \
  --issuer-id {asc_issuer_id} \
  --key-filepath {asc_key_filepath} \
  --dry-run
```

Show the diff output and ask the user to confirm before proceeding.

### 5. Apply the update

Re-run without `--dry-run`:

```bash
ruby fastlane/scripts/update_app_clip_experience.rb \
  --bundle-id {BUNDLE_ID} \
  --version {VERSION} \
  --key-id {asc_key_id} \
  --issuer-id {asc_issuer_id} \
  --key-filepath {asc_key_filepath}
```

### 6. Confirm completion

Tell the user:

> Updated the default App Clip experience subtitles for version {VERSION} in
> App Store Connect. Review the App Clip section to confirm.

## Notes

- The script matches the default experience by `releaseWithAppStoreVersion`.
  If no experience is tied to `{VERSION}` it falls back to the first one
  returned and prints a warning — verify the result in App Store Connect.
- Subtitles longer than 43 characters will be rejected by App Store Connect;
  the script prints a warning before sending them.
- Localized header images are not handled by this skill; update them
  manually in App Store Connect if needed.
