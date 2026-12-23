# Releasing

Every version goes through these steps. Versions are `major.minor.patch`: patch for fixes, minor for new features, major when users have to change their setup.

1. On a branch, set the new number in `VERSION` and add a `## X.Y.Z` section to `CHANGELOG.md`.
2. If the dashboard looks different, run the **Screenshots** workflow on that branch. It redraws the README images from made-up data: the dashboard, and the desk picture with that dashboard on it (`scripts/mockup`).
3. Get the branch into `main`, including the commit that the Screenshots workflow added. "Getting a change into main" in [CLAUDE.md](../CLAUDE.md) has the steps: a review, also for personal data, and `scripts/check.sh` on a Mac.
4. Tag that commit:

   ```sh
   git switch main && git pull
   git tag "v$(cat VERSION)" && git push origin "v$(cat VERSION)"
   ```

The **Release** workflow checks that the tag, `VERSION` and `CHANGELOG.md` agree, builds the app, and publishes it with a checksum on the Releases page. If it fails, nothing is published: fix the cause, then delete the tag and push it again.
