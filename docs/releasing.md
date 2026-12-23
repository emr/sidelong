# Releasing

Every version goes through these steps. Versions are `major.minor.patch`: patch for fixes, minor for new features, major when users have to change their setup.

1. On a branch, set the new number in `VERSION` and add a `## X.Y.Z` section to `CHANGELOG.md`.
2. If the dashboard looks different, run the **Screenshots** workflow on that branch. It redraws the README images from made-up data.
3. Get the branch into `main`, including the commit that the Screenshots workflow added. "Getting a change into main" in [CLAUDE.md](../CLAUDE.md) has the steps: a review, also for personal data, and `scripts/check.sh` on a Mac.
4. Tag that commit:

   ```sh
   git switch main && git pull
   git tag "v$(cat VERSION)" && git push origin "v$(cat VERSION)"
   ```

The **Release** workflow checks that the tag, `VERSION` and `CHANGELOG.md` agree, builds the app, signs it as an update, and publishes it with a checksum on the Releases page. If it fails, nothing is published: fix the cause, then delete the tag and push it again.

## Updates inside the app

Installed copies look at `appcast.xml` of the latest release once a day and offer that version. A click installs it, with [Sparkle](https://sparkle-project.org). So a published release reaches everyone: to take a bad one back, publish a fixed version with a higher number, because copies never go back to a lower one. A release marked as a pre-release isn't offered.

Only the workflow's builds update themselves (`RELEASE=1 ./build.sh`). One you built yourself never does, so it isn't replaced by an older release.

Before the first release, run `scripts/update-key.sh` once and commit the `Resources/update-key.txt` it makes. It creates the key that signs updates, in your Keychain and in the repository's secret `SPARKLE_PRIVATE_KEY`. Keep the Keychain item "Private key for signing Sparkle updates": the secret can't be read back, and installed copies refuse updates signed with another key, so without it everyone has to download the app again by hand.
