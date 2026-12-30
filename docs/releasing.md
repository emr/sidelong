# Releasing

Every version goes through these steps. Versions are `major.minor.patch`: patch for fixes, minor for new features, major when users have to change their setup.

1. On a branch, run `scripts/new-version.sh X.Y.Z`. It writes `VERSION` and moves what's in `changes/` to a new section of `CHANGELOG.md`. That section becomes the release notes, so read it as a user would: order it, and merge what belongs together.
2. Run the **Screenshots** workflow on that branch, also if nothing looks different, because no other check opens the finished app. It redraws the README images from made-up data: the dashboard, and the desk picture with that dashboard on it (`scripts/mockup`). It fails when a card is missing in them. It uses an Intel Mac, because GitHub often has no other one free.
3. Get the branch into `main`, including the commit that the Screenshots workflow added. "Getting a change into main" in [CLAUDE.md](../CLAUDE.md) has the steps: a review, also for personal data, a check on a Mac, and `scripts/merge.sh`.
4. Tag that commit:

   ```sh
   git switch main && git pull
   git tag "v$(cat VERSION)" && git push origin "v$(cat VERSION)"
   ```

Then approve the run: GitHub sends you a mail, or open it under Actions. Or do it in a terminal where `gh` is signed in as the reviewer:

```sh
commit=$(git rev-list -n 1 "v$(cat VERSION)")
run=$(gh run list --workflow release.yml --commit "$commit" --status waiting --json databaseId --jq '.[0].databaseId')
pending="repos/emr/sidelong/actions/runs/$run/pending_deployments"
gh api "$pending" -F "environment_ids[]=$(gh api "$pending" --jq '.[0].environment.id')" -f state=approved -f comment="Approved by the owner"
```

If the owner has told an agent to publish this version, that is the approval: the agent then approves the run like this and doesn't wait for a second yes on GitHub. Without the owner's yes to this very version, it doesn't approve anything.

The **Release** workflow checks that the tag, `VERSION` and `CHANGELOG.md` agree and that the commit is in `main`, runs the tests with the compiler that builds the release, builds the app (for Apple silicon and Intel) and the agent for other computers, signs the app with a Developer ID certificate, has Apple notarize it, signs it as an update, and publishes both with checksums on the Releases page. If this fails, nothing is published: fix the cause, then delete the tag and push it again. If only GitHub or Apple had a bad moment, run the failed job again instead.

A second job, "published", then downloads the files as users do and checks them, and that installed copies are offered the version. If that one fails, the version is already out: leave the tag alone. Run that job again, and if it's right, publish a fixed version with a higher number.

## Signing with an Apple Developer account

macOS opens a downloaded app without a warning only if it's signed with a Developer ID certificate and Apple has notarized it, which means checked it for malware. It also keeps permissions such as Input Monitoring from one version to the next.

Before the first release, and again each year before the certificate ends, the repository's owner runs `scripts/apple-signing.sh`, after `scripts/update-key.sh`. It asks in windows for a certificate and a key from Apple's website, and puts them into the GitHub environment `release` and the login Keychain. Versions that are already out keep working when a certificate ends. After renewing, delete the old certificate in Keychain Access, because codesign refuses a name that two of them have.

To try it on that Mac: `RELEASE=1 SIGN_IDENTITY="Developer ID Application" ./build.sh && scripts/notarize.sh`. Apple usually answers within minutes, but can take days for an account's first app. The Mac App Store isn't an option: its apps can't use the private parts of macOS that Sidelong needs to talk to monitors.

## Updates inside the app

Installed copies look at `appcast.xml` of the latest release once a day and offer that version. A click installs it, with [Sparkle](https://sparkle-project.org). So a published release reaches everyone: to take a bad one back, publish a fixed version with a higher number, because copies never go back to a lower one. A release marked as a pre-release isn't offered.

Only the workflow's builds update themselves (`RELEASE=1 ./build.sh`). One you built yourself never does, so it isn't replaced by an older release.

Before the first release, run `scripts/update-key.sh` once and commit the `Resources/update-key.txt` it makes. It creates the key that signs updates, in your Keychain, and puts it in the GitHub environment `release`, which only tags `v*` can use and only after you approve the run.

Keep the Keychain item "Private key for signing Sparkle updates" (account `sidelong`). GitHub never shows the secret again, and installed copies refuse updates signed with another key, so without it everyone has to download the app again by hand. To move it to another Mac, use Sparkle's tool, which `swift package resolve` puts in `.build/artifacts/sparkle/Sparkle/bin`:

1. On the old Mac: `generate_keys --account sidelong -x key-file`
2. Bring the file over in a safe way, then on the new Mac: `generate_keys --account sidelong -f key-file`
3. Delete the file on both.
