# Publishing a version

GitHub builds and publishes the app. Nothing has to be uploaded by hand.

1. Raise `MARKETING_VERSION` in `Config/Brand.xcconfig`, for example to `1.1.0`.
2. Give the version its own section in `CHANGELOG.md`: `## [1.1.0] - 2027-01-31`. It becomes the text of the release.
3. Commit, push and wait until CI is green.
4. Tag that commit and push the tag:

   ```sh
   git tag -a v1.1.0 -m "Kadraj 1.1.0"
   git push origin v1.1.0
   ```

`.github/workflows/release.yml` checks that tag, version and changelog agree, builds the app for Apple silicon and Intel and
publishes a DMG for people and a ZIP for the update inside the app. Installed copies offer the version within a day.

## Signing

The release works without any secret. What changes with them:

| Secrets | First download | After an update |
|---|---|---|
| none | "Open Anyway" once | Screen Recording has to be allowed again |
| `SIGNING_CERTIFICATE`, `SIGNING_PASSWORD` from `scripts/make-certificate.sh` | "Open Anyway" once | The signature stays the same, so the permission should stay |
| The same two with a Developer ID certificate, and `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`, `NOTARY_PASSWORD` | Opens without a warning | The permission stays |

`scripts/make-certificate.sh` is free, runs once and prints the two commands that store its result. Do it before the first
release: installed copies accept an update only from the certificate they were signed with. The third way needs a paid Apple
Developer account; `NOTARY_PASSWORD` is an app-specific password.

## How an update is checked

The app accepts a release only from its own repository, only with the checksum GitHub publishes for the file, only if it is
the same app in the promised version with an intact signature, and, when the installed copy is signed with a certificate, only
from the same one. Otherwise nothing is installed and the release page is offered.
