# Wattcher

## App boundaries

- Apple silicon MacBooks with macOS 14 or later. Swift 6. Host.swift owns background sampling. Widget.swift reads the last snapshot through Shared.swift. Match the team-prefixed app group and sandbox entitlements in both bundles.
- Use `./build.sh` with an Apple Development identity. `./install.sh` replaces and starts the local app. Tests need no signing identity.
- Preserve sensor timestamps, stale data expiry, charging direction and independent write and reload limits. Stop sampling during sleep and after the last widget is removed. Never control charging or upload readings.
- Only on a test Mac, use `./test.sh --live --timers`. For a running install in either Applications folder, `python3 Tests/performance.py --seconds 130` measures helper and widget activity. Use `--app` to select a copy. Compare the same placement and power state. Discard samples with partial process coverage.

## Development

- Use native Swift and system frameworks by default. Document non-obvious invariants, trade-offs and failure behavior with `///`. Keep behavior changes separate from mechanical formatting.
- Run `./Tools/quality.sh setup` once for the pinned SwiftLint download. Use `./Tools/quality.sh format` for intentional formatting, then `./Tools/quality.sh` and `./test.sh`. Check the diff. Keep tests offline, deterministic and independent of formatting.
- Add a regression test for each fix. Verify keyboard and VoiceOver behavior for UI changes. Avoid collecting personal data, hardware identifiers or secrets in diagnostics.
- Compare background CPU, memory, wakeups, writes and installed size with the prior release under equivalent conditions. Investigate repeatable regressions before shipping.

## Releases

- Follow [RELEASING.md](RELEASING.md) to prepare and verify an archive. Use semantic versions, 0.x for betas and a separate increasing build number for each installable build. Never publish from a test workflow.
- Before feature and major releases, require a separate AI reviewer to examine the diff, test evidence, performance, privacy and maintainability. Record the reviewed commit, findings and resolution in the PR or release checklist. Scale patch review to risk.
- Verify the signed, notarized app from the extracted release ZIP, its license, stapled ticket, Gatekeeper acceptance and SHA-256. Keep signing material and local logs out of Git.
