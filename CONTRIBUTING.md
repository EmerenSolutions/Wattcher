# Contributing to Wattcher

For a bug, [open an issue](https://github.com/EmerenSolutions/Wattcher/issues/new/choose) with reproduction steps, the app version, macOS build and Mac model. Describe what you expected and omit serial numbers, raw battery reports and personal paths. For larger changes, discuss the behavior first. See [AGENTS.md](AGENTS.md) for engineering guidance.

## Install from source

The build scripts use Apple’s command-line tools without third-party packages. You’ll need the following.

- An Apple silicon MacBook running macOS 14 or later
- A recent Xcode with Swift 6.2 or later
- An Apple Development certificate with its private key in your keychain

```sh
git clone https://github.com/EmerenSolutions/Wattcher.git
cd Wattcher
./install.sh
```

Keep only one installed copy of Wattcher. The installer builds, signs and launches `~/Applications/Wattcher.app`. To update a Git checkout, run `git pull --ff-only` and then `./install.sh`. To build without installing, run `./build.sh`. It prints the path to the signed app.

The build reuses the installed app’s signing identity when available or selects the only Apple Development identity. To choose one explicitly, replace the placeholder with its SHA-1 fingerprint from the first command.

```sh
security find-identity -v -p codesigning
SIGN_IDENTITY="YOUR_CERTIFICATE_SHA1" ./install.sh
```

## Local checks

The offline suite needs a recent Xcode with Swift 6.2 or later on Apple silicon. No certificate is required for these checks. Building the installable app and widget requires an Apple Development identity. See [source installation](#install-from-source).

Preserve the hardware timestamp, distinguish missing data from zero watts and test both widget sizes. Keep changes to disk writes, sensor polling and reload requests measurable. The widget and helper must share the same signed App Group. Never change charging behavior.

From the repository root, install the pinned SwiftLint version once with `./Tools/quality.sh setup`. The script checks the download against its SHA-256 digest. Run both checks before submitting a change.

```sh
./Tools/quality.sh
./test.sh
```

The offline suite runs fixture and integration tests, Swift type checks and widget rendering checks. It needs no installed copy of Wattcher. Run `./preview.sh` to regenerate the README preview from fixed readings.

Use `./Tools/quality.sh format` for intentional formatting and review the diff before committing. Keep unrelated reformatting separate.

For changes to signing, packaging or build numbers, also run `python3 Tools/test_release.py` and `./Tools/test-packaging.sh`. These use disposable files, isolated counters and ad hoc signatures. They never install or launch Wattcher.

## Pull requests

1. Branch from current `main` in your fork. Keep the change focused and include a regression test for a fix.
2. Describe the behavior before and after the change, how you tested it and any remaining hardware limitations. For UI changes, include a screenshot and check keyboard access and VoiceOver.
3. For background work, compare [performance](Docs/Performance.md) under the same conditions. For sampler changes, exercise missing telemetry, unplugging, sleep, wake and widget removal. Use `./test.sh --live --timers` only on a test MacBook to check the hardware sensor and fallback timer. Omit serial numbers, raw battery reports and personal paths.
4. Open a pull request against `main`. The `offline` check must pass on an up-to-date branch. Leave signing credentials, local measurements and generated bundles out of Git.
