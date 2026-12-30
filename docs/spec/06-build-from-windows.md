# Build and install from Windows

Nobody here owns a Mac. Code is written and checked on Linux, GitHub's cloud Macs build it, and the result is installed on the iPhone from a Windows computer.

## Checks before every push

```bash
scripts/install-swift-linux.sh ~/swift && export PATH="$HOME/swift/usr/bin:$PATH"   # once, about 30 seconds
scripts/check-linux.sh
```

- The installer takes the official Swift toolchain from Docker Hub, because `download.swift.org` is blocked in Claude's cloud containers.
- The check runs the `CamCore` tests, parses every Swift file, validates the JSON resources, fails if `AppEnvironment.live()` uses a fake, and rejects `try!`, `as!`, `fatalError` and a few things that are known not to compile on a Mac.
- It can't see type errors in code that uses Apple's frameworks. Only a cloud Mac can. Don't type-check against a downloaded copy of Apple's SDK: its license only allows use on Apple hardware.

Because type errors cost Mac minutes, re-read the code against **iOS camera rules** before asking for a build. Optionals, actor isolation, `Sendable`, argument labels, `private` members used from another file and availability are where most errors came from.

## Mac minutes

The repository is public, and GitHub's [standard machines](https://docs.github.com/en/actions/reference/runners/github-hosted-runners), `xcode-27` included, are free and unlimited for public repositories. If it becomes private again, GitHub includes $12 of machine time a month, and each job is rounded up to whole minutes. A standard Mac costs $0.062 a minute, which makes about 190 minutes, and Linux jobs come out of the same $12.

An install file alone takes about 5 minutes, `both` 8 to 16, because the 250 or so Simulator tests run too.

1. No workflow starts a Mac by itself. `app.yml` and `film-engine.yml` run only when someone starts them, through the API or by pushing a branch that starts with `mac/`.
2. Merge everything that is ready, run `check-linux.sh`, then build once.
3. Read the whole log and fix every error in it before the next run. The build continues after errors, so one run shows as many as possible.
4. Add every run to [`docs/mac-minutes.md`](../mac-minutes.md). While the repository is private, stop at 170 in a month and ask the owner.
5. A newer push to the same branch stops the run before it.

### Start a build and read it

```bash
R=repos/tgao09/camera-app
gh api -X POST $R/actions/workflows/app.yml/dispatches -f ref=main -f 'inputs[job]=both'      # ipa, tests or both
gh api "$R/actions/workflows/app.yml/runs?per_page=1" --jq '.workflow_runs[0] | [.id, .status, .conclusion] | @tsv'
gh api "$R/actions/runs/<run id>/jobs" --jq '.jobs[0].id'
gh api "$R/actions/jobs/<job id>/logs" | sed -n '/=== Problems found/,/=== End of problems/p'   # every error and warning once
```

- If the API refuses to start a run, push the commit to a branch instead: `mac/ipa-<n>`, `mac/tests-<n>`, `mac/both-<n>` or `mac/film-engine-<n>`. It starts the same job.
- Claude can read logs but can't download build artifacts, because that storage host is blocked. `build-ipa.sh` therefore prints the contents of the install file into the log.
- After a Simulator run, `scripts/publish-screenshots.sh` puts the pictures on the `ci/screenshots` branch. Each run replaces the last one.
- Install files are kept for 14 days, logs for 7.

## Files

| File | What it does |
| --- | --- |
| `project.yml` | The whole Xcode project, made by XcodeGen 2.49.1. App name, bundle ID, permissions and file sharing are here |
| `scripts/generate.sh` | Runs XcodeGen, and links the film engine only if it has been fetched |
| `scripts/run-xcodebuild.sh` | Runs `xcodebuild`, keeps the full log, and repeats every error and warning once at the end |
| `scripts/build-ipa.sh` | Unsigned Release build, packed as `ProCam-unsigned.ipa` with its checksum, `build-info.json` and debug symbols |
| `scripts/test-simulator.sh` | Runs `AppTests` on the iPhone 18 Pro simulator with the fake camera, and fails if none ran |
| `scripts/build-film-engine.sh`, `fetch-film-engine.sh`, `bake-looks.sh` | See **Film engine** |
| `scripts/make-neutral-lut.sh` | Writes the LUT behind *Effects only* |
| `scripts/read_report.py` | Reads the report of a phone test |
| `.github/workflows/linux.yml` | The Linux check, on pull requests and on `main` |
| `.github/workflows/app.yml` | `ipa`, `tests` or `both`, on the `xcode-27` runner with Xcode 27.2 |
| `.github/workflows/film-engine.yml` | Builds the engine and stores it as a release |

There is no entitlements file. None of the features need one, and a free Apple ID can't grant most of them anyway.

## Install on the iPhone

This way works, tried with build 15. Once, about 15 minutes:

1. On the Windows computer, install Sideloadly from sideloadly.io, plus iTunes and iCloud from Apple's website, not from the Microsoft Store.
2. Connect the iPhone with a cable and tap Trust.

Each build:

1. Open the finished *App build* run on GitHub, download `ProCam-<number>`, and unzip it.
2. Drag `ProCam-unsigned.ipa` into Sideloadly, enter an Apple ID, press Start. Sideloadly needs the password of that Apple ID, so some people use a separate one.
3. First time only: on the phone, turn on Developer Mode under Settings, Privacy & Security, then restart. Then trust the Apple ID under Settings, General, VPN & Device Management.
4. With a free Apple ID the app runs for 7 days. Sideloadly can refresh it by itself while the computer is on and reaches the phone. Installing a newer build over the old one with the same Apple ID keeps the files. **Deleting the app deletes them.**

A free Apple ID allows 3 sideloaded apps at once and 10 app IDs a week. With a paid developer account the same workflow could sign and upload to TestFlight. That isn't built.

## Finding bugs without a debugger

- The app writes `Documents/Reports/log-<date>.txt`.
- *Send report* in Settings makes a single file. **Tests and report file** has the format.
- Crashes: on the phone, Settings, Privacy & Security, Analytics & Improvements, Analytics Data, then share the file that starts with `ProCam`. The debug symbols are in the same download as the install file, so `llvm-symbolizer` or `atos` can turn addresses into line numbers.
- At launch, the app checks whether the last run ended cleanly and offers the report if it didn't.
