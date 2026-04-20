fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios beta

```sh
[bundle exec] fastlane ios beta
```

Push a new beta build to TestFlight

### ios upload_release_notes

```sh
[bundle exec] fastlane ios upload_release_notes
```

Upload translated release notes to App Store Connect for a given version.
        Creates the version in App Store Connect if it doesn't already exist.
        Reads release notes from fastlane/metadata/{locale}/release_notes.txt for each supported locale.

        Required parameters:
          version:          Version number (e.g. 1.34.0)
          asc_key_id:       App Store Connect API Key ID
          asc_issuer_id:    App Store Connect API Issuer ID
          asc_key_filepath: Path to the .p8 key file

        Usage: bundle exec fastlane upload_release_notes version:1.34.0 asc_key_id:ABC123 asc_issuer_id:xyz-456 asc_key_filepath:~/AuthKey.p8

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
