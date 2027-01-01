# Releasing Wattcher

## Check the candidate

Use a clean checkout of the reviewed commit on an Apple silicon Mac with Xcode, Python 3 and the existing Apple Development identity. Xcode must already have access to the matching team's Developer ID signing and notarization. If several development identities are available, set `SIGN_IDENTITY` as described in the [source installation guide](CONTRIBUTING.md#install-from-source).

1. Confirm the next version in `Resources/Info.plist`. Check the existing tags and GitHub Releases. Never move a published tag or submit an existing release again.
2. Run `./Tools/quality.sh`, `./test.sh`, `python3 Tools/test_release.py` and `./Tools/test-packaging.sh`. The release test simulates Git and Xcode without any network requests. The packaging test builds the real host and extension twice in parallel using an isolated counter and ad hoc signatures. Its outputs are disposable. No developer credentials are needed in CI.
3. On the test Mac, check both widget sizes, stale data, sleep and wake, and [removal and restoration of the final widget](Docs/Performance.md#widget-removal). Compare performance with the previous build. For feature and major releases, record the independent review and resolved findings on the PR. See [AGENTS.md](AGENTS.md).
4. Confirm the target commit passed CI and keep that checkout unchanged through packaging. Record the version, commit, prior build number, test results and release notes.

## Build and submit

Set `TEAM_ID` to the ten-character team identifier and `LAST_BUILD` to the highest build already issued across machines. Use one release Mac at a time. The shared counter and locks serialize local builds across checkouts. They cannot coordinate two different Macs.

```sh
DIR=$(python3 Tools/release.py prepare "$TEAM_ID" --last-build "$LAST_BUILD")
printf '%s\n' "$DIR"
```

Both `prepare` and `submit` require a clean checkout and check for the version tag locally and on `origin`. Remote access is required. Create the tag only after notarization and verification.

Preparation reserves `~/Library/Developer/Wattcher/Releases/<version>` before building. All checkouts on this user account share one workspace per version. The tool builds committed source and creates an Xcode archive locally. Save the printed directory and build number. The archive, export options and submission records must remain private. Preparing does not upload anything.

Preparation records the archive contents, commit and export options in `prepared.sha256`. Submission checks this record before contacting Apple. If preparation fails or an input changes, inspect the existing directory. If no submission has ever started and you need a fresh candidate, move the incomplete workspace aside before preparing again. Preserve any workspace containing `submission-started`.

Run the following command **once** when authorized to submit to Apple. Xcode uses automatic Developer ID signing and retains the version and build number.

```sh
python3 Tools/release.py submit "$DIR"
```

An interrupted upload can still reach Apple. The tool records the attempt before starting Xcode and prevents a second submission from the same directory. Check the original archive's status and Xcode logs before considering another upload.

## Export and verify

```sh
python3 Tools/release.py finish "$DIR"
```

If Xcode reports that the archive is processing, wait and repeat only `finish` with the same directory. An error is not an approval. Inspect Xcode's message before retrying. An accepted export must carry a valid stapled ticket. The tool creates a ZIP, extracts it and checks the host and widget identifiers, versions, arm64 binaries, extension entry point, sandbox, shared team-prefixed app group, Developer ID signatures, timestamps, hardened runtime and MIT license. It also runs deep signature verification, stapler validation, Gatekeeper assessment and `syspolicy_check distribution`.

Packaging uses the temporary accepted export. Directories and executables use 0755, other files use 0644. The verifier checks the exact file list and permissions before extraction and compares every extracted file with the export. For intentional resource changes update `layout()` and its fixtures together.

Only the verified ZIP and matching SHA-256 file in `$DIR/assets` belong on GitHub. Publication is a separate action. Confirm the tag points at the commit in `$DIR/commit`, mark 0.x releases as prereleases, and supply release notes and installation instructions. Download both assets into an empty folder. Set `ZIP` to the downloaded ZIP path and `BUILD` to the number recorded during preparation.

```sh
python3 Tools/release.py verify "$ZIP" "$TEAM_ID" "$BUILD"
```

Verification of a published ZIP works from a checkout with the same app version and license, even when the version already has a tag. Compare the downloaded checksum with the local release copy. Confirm the README points to the correct asset and the documented installed size still holds.
