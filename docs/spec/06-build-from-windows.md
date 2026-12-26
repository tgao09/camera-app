# Build and install from Windows

Nobody here owns a Mac. Agents write and check code on Linux, GitHub’s cloud Macs build it, and tony installs the result from a Windows laptop.

All files named below exist, ready to copy, in the project’s Library under `spec/reference/`, laid out like the repository. The shell scripts pass a syntax check and `check-linux.sh` has run. A small test app was built twice on GitHub’s xcode-27 machine on December 26 with Xcode 27.2, including a Metal shader and an unsigned install file, in about 25 seconds a run. These scripts themselves haven’t run on a Mac yet, so WP-00 expects to fix small things on the first build.

## Checks an agent runs before every push

```bash
scripts/install-swift-linux.sh ~/swift && export PATH="$HOME/swift/usr/bin:$PATH"   # once, about 30 seconds
scripts/check-linux.sh                                                              # a few seconds
```

- The installer takes the official Swift 6.4 toolchain from Docker Hub, because `download.swift.org` is blocked in Claude’s cloud containers.
- The check runs the `CamCore` tests, parses every Swift file for syntax errors, validates the JSON resources, and rejects `try!`, `as!` and `fatalError`.
- It can’t see type errors in code that uses Apple’s frameworks. Only a cloud Mac can. Don’t type-check against a downloaded copy of Apple’s SDK: its license only allows use on Apple hardware.

Because type errors cost Mac minutes, an agent re-reads its own code against **iOS camera rules** before asking for a build: optionals, actor isolation, `Sendable`, argument labels and availability are where most errors come from.

## The Mac minute budget

The repo is private, so GitHub includes $12 of machine time a month. A standard Mac costs $0.062 a minute and each job is rounded up. That is about 190 minutes. Linux costs about a tenth as much, but every Linux minute comes out of the same $12.

| Use | Minutes | Runs a month |
| --- | --- | --- |
| Film engine, once | 2 | 1 |
| Install file, estimated | 5 to 6 | about 25 |
| Simulator tests | 7 to 9 | 2 or 3 |

Rules:

1. No workflow starts a Mac by itself. `app.yml` and `film-engine.yml` run only when someone starts them, through the API or by pushing a branch that starts with mac/.
2. Merge a wave first, then build once. Parallel packages share one build.
3. A Mac build starts only after `check-linux.sh` passes. It also lists every fake part that `AppEnvironment.live()` still uses, and fails if any is left once `App/Diagnostics/BenchRunner.swift` exists.
4. Read the whole log and fix every error in it before the next run. The build continues after errors so one run shows as many as possible.
5. Keep a tally in `docs/mac-minutes.md`: date, run number, minutes, result. Stop at 170 and tell the coordinator. Without a card on file, GitHub stops builds at the limit.
6. Simulator tests run at the end of waves 2, 4 and 5, not for every change.

### Start a build and read it with the GitHub API

```bash
R=repos/tgao09/camera-app
gh api -X POST $R/actions/workflows/app.yml/dispatches -f ref=main -f 'inputs[job]=ipa'
gh api "$R/actions/workflows/app.yml/runs?per_page=1" --jq '.workflow_runs[0] | [.id, .status, .conclusion] | @tsv'
gh api "$R/actions/runs/<run id>/jobs" --jq '.jobs[0].id'
gh api "$R/actions/jobs/<job id>/logs" | sed -n '/=== Problems found/,/=== End of problems/p'   # every error and warning once
```

- On December 26 the API did refuse, because `main` isn't the default branch and agents can't change that setting. Until tony switches it, start every run by pushing a branch.
- If the API refuses to start a run, push the commit to a branch instead: `mac/ipa-<n>`, `mac/tests-<n>`, `mac/both-<n>` or `mac/film-engine-<n>`. It starts the same job. Starting by API works only once the workflow file is on the default branch.
- Agents can read logs but can’t download build artifacts, because that storage host is blocked for them. `build-ipa.sh` therefore prints the contents of the install file into the log.
- After a simulator run, `scripts/publish-screenshots.sh` puts the pictures on the `ci/screenshots` branch. Fetch that branch and look at them. Each run replaces the last one.

## Files

| File | What it does |
| --- | --- |
| `project.yml` | The whole Xcode project, shown below |
| `scripts/generate.sh` | Runs XcodeGen, and links the film engine only if it has been fetched |
| `scripts/run-xcodebuild.sh` | Runs `xcodebuild`, keeps the full log, and repeats every error and warning once at the end of the job's log |
| `scripts/make_icon.py` | Draws the app icon |
| `scripts/build-ipa.sh` | Unsigned Release build, packed as `ProCam-unsigned.ipa` with its checksum, `build-info.json` and debug symbols |
| `scripts/test-simulator.sh` | Runs `AppTests` on the newest iPhone 18 Pro simulator with the fake camera, lists every test with its result, and fails if none ran |
| `scripts/build-film-engine.sh`, `fetch-film-engine.sh`, `bake-looks.sh` | See **Film engine** |
| `.github/workflows/linux.yml` | The Linux check on pull requests and on `main` |
| `.github/workflows/app.yml` | By hand: `ipa`, `tests` or `both`, on the `xcode-27` runner with Xcode 27.2. Nothing in this spec needs the 27.3 kit |
| `.github/workflows/film-engine.yml` | By hand: builds the engine and stores it as a release |

```yaml
# project.yml
name: ProCam
include:
  - path: Vendor/FilmEngine/project.include.yml
    relativePaths: false
    enable: ${FILM_ENGINE_ENABLED}
options:
  minimumXcodeGenVersion: 2.49.1
  deploymentTarget:
    iOS: "27.0"
  createIntermediateGroups: true
settings:
  base:
    SWIFT_VERSION: "6.0"
    SWIFT_STRICT_CONCURRENCY: complete
    MARKETING_VERSION: "0.1.0"
    CURRENT_PROJECT_VERSION: "1"
    GIT_COMMIT: local
    DEBUG_INFORMATION_FORMAT: dwarf-with-dsym
packages:
  CamCore:
    path: Packages/CamCore
targets:
  ProCam:
    type: application
    platform: iOS
    sources:
      - path: App
    dependencies:
      - package: CamCore
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: app.procam.camera
        TARGETED_DEVICE_FAMILY: "1"      # here, because XcodeGen's own target default beats the project setting
        SWIFT_OBJC_BRIDGING_HEADER: App/Support/ProCam-Bridging-Header.h
        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
        CODE_SIGN_STYLE: Automatic
    info:
      path: App/Support/Info.plist
      properties:
        CFBundleDisplayName: ProCam
        CFBundleShortVersionString: $(MARKETING_VERSION)
        CFBundleVersion: $(CURRENT_PROJECT_VERSION)
        ProCamCommit: $(GIT_COMMIT)
        NSCameraUsageDescription: ProCam records video and takes photos with the camera.
        NSMicrophoneUsageDescription: ProCam records sound with your video.
        NSPhotoLibraryAddUsageDescription: ProCam can add finished photos and videos to your library.
        UIFileSharingEnabled: true
        LSSupportsOpeningDocumentsInPlace: true
        CFBundleDocumentTypes:
          - CFBundleTypeName: LUT
            CFBundleTypeRole: Viewer
            LSHandlerRank: Alternate
            LSItemContentTypes: [app.procam.cube]
        UTImportedTypeDeclarations:
          - UTTypeIdentifier: app.procam.cube
            UTTypeDescription: LUT
            UTTypeConformsTo: [public.data]
            UTTypeTagSpecification:
              public.filename-extension: [cube]
        UILaunchScreen: {}
        UIApplicationSceneManifest:
          UIApplicationSupportsMultipleScenes: false
        UISupportedInterfaceOrientations:
          - UIInterfaceOrientationLandscapeRight
          - UIInterfaceOrientationLandscapeLeft
        UIStatusBarHidden: true
        UIUserInterfaceStyle: Dark
        CADisableMinimumFrameDurationOnPhone: true
        ITSAppUsesNonExemptEncryption: false
  AppTests:
    type: bundle.unit-test
    platform: iOS
    sources:
      - path: AppTests
    dependencies:
      - target: ProCam
      - package: CamCore
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
schemes:
  ProCam:
    build:
      targets:
        ProCam: all
        AppTests: [test]
    test:
      targets: [AppTests]
```

`UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` are what make the app’s folder appear in the Files app and in Apple Devices on Windows. No entitlements file: none of the features need one, and a free Apple ID can’t grant most of them anyway.

## How tony installs it

Once, about 15 minutes:

1. On the laptop, install Sideloadly from sideloadly.io, plus iTunes and iCloud from Apple’s website, not from the Microsoft Store.
2. Use a spare Apple ID, because Sideloadly needs its password.
3. Connect the iPhone with a cable and tap Trust.

Each build:

1. Open the finished *App build* run on GitHub, download `ProCam-<number>`, and unzip it.
2. Drag `ProCam-unsigned.ipa` into Sideloadly, enter the Apple ID, press Start.
3. First time only: on the phone, turn on Developer Mode under Settings, Privacy & Security, then restart. Then trust the Apple ID under Settings, General, VPN & Device Management.
4. The app runs for 7 days. Sideloadly can refresh it by itself while the laptop is on and reaches the phone. Installing a newer build over the old one with the same Apple ID keeps the files. Deleting the app deletes them.

A free Apple ID allows 3 sideloaded apps at once and 10 app IDs a week.

**Later, with the $99 account:** the same workflow signs with a certificate and an App Store Connect key kept as repository secrets, and uploads to TestFlight. Builds then last 90 days and need no cable. Don’t build this until tony has the account. It installs as a different app, so tony copies clips off first.

## Finding bugs without a debugger

- The app writes `Documents/Reports/log-<date>.txt`. WP-03 defines what goes in.
- One button makes a single report file. **Tests and report file** has the format.
- Crashes: on the phone, Settings, Privacy & Security, Analytics & Improvements, Analytics Data, then share the file that starts with `ProCam`. The build’s debug symbols are in the same download as the install file, so an agent can turn addresses into line numbers with `llvm-symbolizer` or `atos` on a runner.
- At launch, the app checks whether the last run ended cleanly and offers the report if it didn’t.
