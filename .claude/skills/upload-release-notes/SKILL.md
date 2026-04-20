---
name: upload-release-notes
description: Upload translated release notes to App Store Connect for an existing version
disable-model-invocation: true
allowed-tools: Bash(bundle exec fastlane *)
argument-hint: "[version]"
---

# Upload Release Notes

Uploads translated release notes to App Store Connect for an existing version.

This skill assumes:
- The version already exists in App Store Connect (or will be created)
- Release notes are already written in `fastlane/metadata/{locale}/release_notes.txt`

## Usage

```
/upload-release-notes [version]
```

If a version is provided as `$ARGUMENTS`, use it directly.
If not provided, ask the user for the version number.

---

## Steps

### 1. Get version number

Use `$ARGUMENTS` as the version if provided. Otherwise ask:

> Which version should I upload release notes for? (e.g., 1.34.0)

Store it as `VERSION`.

### 2. Verify release notes exist

Check that release notes files exist for the expected locales:

```
fastlane/metadata/en-US/release_notes.txt
fastlane/metadata/de-DE/release_notes.txt
fastlane/metadata/es-ES/release_notes.txt
fastlane/metadata/fr-FR/release_notes.txt
fastlane/metadata/it/release_notes.txt
fastlane/metadata/ja/release_notes.txt
fastlane/metadata/ko/release_notes.txt
fastlane/metadata/pt-PT/release_notes.txt
fastlane/metadata/ro/release_notes.txt
fastlane/metadata/sv/release_notes.txt
```

If any are missing, warn the user but continue (fastlane will skip missing locales).

### 3. Read App Store Connect credentials

Read credentials from `~/.claude/settings.json`:

```json
{
  "ios": {
    "asc_key_id": "ABC123XYZ",
    "asc_issuer_id": "12345678-1234-1234-1234-123456789012",
    "asc_key_filepath": "/Users/username/.appstoreconnect/AuthKey_ABC123XYZ.p8"
  }
}
```

If credentials are not found, inform the user:

> I couldn't find App Store Connect credentials in `~/.claude/settings.json`.
>
> Please add them under the `ios` key:
> ```json
> {
>   "ios": {
>     "asc_key_id": "your-key-id",
>     "asc_issuer_id": "your-issuer-id",
>     "asc_key_filepath": "/path/to/AuthKey_XXX.p8"
>   }
> }
> ```

Then stop execution.

### 4. Upload release notes via fastlane

Run the fastlane command with credentials as parameters:

```bash
bundle exec fastlane upload_release_notes \
  version:{VERSION} \
  asc_key_id:{asc_key_id from settings.json} \
  asc_issuer_id:{asc_issuer_id from settings.json} \
  asc_key_filepath:{asc_key_filepath from settings.json}
```

### 5. Confirm completion

Tell the user:

> Release notes for version {VERSION} have been uploaded to App Store Connect in 10 languages.
>
> The version is now ready to receive a build.
