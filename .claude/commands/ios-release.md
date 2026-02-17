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
| Portuguese | `pt-BR`     | Brazilian Portuguese                 |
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
- `fastlane/metadata/pt-BR/release_notes.txt` — Portuguese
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

Run the fastlane lane that uploads the metadata for all locales:

```bash
bundle exec fastlane upload_release_notes version:{RELEASE_VERSION}
```

This requires the following environment variables to be set (App Store Connect API key):

| Variable            | Description                                      |
|---------------------|--------------------------------------------------|
| `ASC_KEY_ID`        | Key ID from App Store Connect → Users & Access   |
| `ASC_ISSUER_ID`     | Issuer ID from App Store Connect → Users & Access|
| `ASC_KEY_FILEPATH`  | Local path to the downloaded `.p8` key file      |

If these are not set, fastlane will fall back to interactive Apple ID authentication.

### 8. Confirm and summarise

Tell the user:
- The release branch `release-{RELEASE_VERSION}` has been pushed
- The tag `release-{RELEASE_VERSION}` was pushed, triggering the minor-version bump on `main`
- Release notes in 10 languages have been uploaded to App Store Connect
- The App Store Connect version `{RELEASE_VERSION}` is ready to receive a build
