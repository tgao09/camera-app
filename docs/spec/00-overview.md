# ProCam: overview

An iPhone camera app for one phone, an iPhone 18 Pro on iOS 27. Everything described in `docs/spec/` is built. What is proven, unproven or still to do is in [`docs/status.md`](../status.md).

These docs describe the app as it is on `main` and the reasons that the code can't show. They don't repeat types or numbers that one look into the code gives. Where a doc and the code disagree, the code wins, and the doc gets fixed.

| Tab | What is in it |
| --- | --- |
| [01 Shared contracts](01-shared-contracts.md) | Units, the types between modules, and what each part promises to its callers |
| [02 iOS camera rules](02-ios-camera-rules.md) | What iOS 27 allows, and how the session, exposure, recording and photos are set up. Required for camera code |
| [03 Colour and clipping](03-colour-and-clipping.md) | Apple Log 2, matrices, clip points, zebras, our own Log |
| [04 Film engine](04-film-engine.md) | The Vogel engine, the film looks, the fallback |
| [05 Reuse register](05-reuse-register.md) | Which outside code may be used |
| [06 Build and install from Windows](06-build-from-windows.md) | Checks on Linux, cloud Macs, installing |
| [07 Capture, recording and the phone test](07-capture-and-bench.md) | Camera engine, recorders, preview, test bench |
| [08 Screens, takes and library](08-screens-and-takes.md) | Main screen, dial, LUTs, zebras, modes, library, drives |
| [09 Looks, photos and exports](09-looks-photos-exports.md) | Photo mode, RAW develop, film looks, exports, own Log |
| [10 Tests and report file](10-tests-and-report.md) | AppTests, the 15 phone checks, the report's format |
| [11 Risks and sources](11-risks-and-sources.md) | What can still go wrong, and where the facts come from |

## The app

ProCam has two modes on one screen, with the phone upright or sideways.

- **Video:** records clean Apple Log 2, in ProRes 422 LT unless another format is picked, into Pro Video Storage. Open gate comes as small Log 2, as ProRes RAW, and as full-size Log made by the app. The screen shows a preview look and zebras that match the sensor's measured clip point. The file stays untouched.
- **Photo:** saves 48 MP ProRAW, 48 MP HEIF or 12 MP plain RAW. A RAW photo can get a film look or a LUT, as often as wanted.
- **Exports:** files made from a take or photo afterwards. A take becomes a Log 2 file to grade, or a graded video, optionally held still like on a tripod.
- **Controls:** iris, shutter, ISO, focus and white balance by hand, each with an auto setting.
- **Files:** land in the app's own folder, visible in the Files app and in Apple Devices on Windows. Nothing goes to Photos by itself.

**Not in scope:** iPad, Android, the front camera, streaming, cloud sync, accounts, analytics, the App Store, and any other iPhone.

### Words

The screen uses these, and so should every new text:

| Word | Meaning |
| --- | --- |
| Take | One recorded clip. The clean file is never changed |
| Preview look | A look that is only on the screen. The take remembers it |
| Recorded look | A look that goes into the file. There is no clean copy then |
| Export | A file made from a take or a photo afterwards. The code often still says *finished copy* |
| Film simulation, LUT, No film | The three kinds of look. *Effects only* is the look with neither film nor LUT |

## Settled choices

| Topic | Choice | Why |
| --- | --- | --- |
| Language | Swift 6 language mode, SwiftUI, Metal. Objective-C only for the exception shim, C++ only inside the film engine | The camera API throws Objective-C exceptions that Swift can't catch |
| Target | iOS 27.0, built with Xcode 27.2 | Iris control and Pro Video Storage are new in iOS 27 |
| Recording path | `AVCaptureVideoDataOutput` into `AVAssetWriter`, one stream shared with the preview | Avoids the reported ProRes failure when a movie output and a data output run together. `AVCaptureMovieFileOutput` is the fallback |
| Lenses | Physical cameras only, one at a time | iOS can't swap lenses or shift exposure mid-shot |
| Log | Apple Log 2 only | One curve and one gamut to get right |
| Film model | The Apache-2.0 engine Vogel behind our own protocol, with baked LUTs as fallback | It already does the whole chain, live and for stills |
| Other outside code | Small, credited files from MIT projects. No package dependencies | See the reuse register |
| Stabilization | Apple's own while recording, off by default. *Hold still* in exports | iOS steadies better than the app could, and an export can take its time |
| Defaults | 4K Log 2 at 24 fps, ProRes 422 LT, 48 MP ProRAW, grain 25, no automatic exports, stabilization off | Clean material first, looks later |
| Signing | Unsigned builds, signed on the owner's computer | No certificate in the repository |

## Architecture

```text
Screens (SwiftUI) <-> AppModel, main actor
      | requests                ^ snapshots
      v                         |
CaptureEngine, camera actor: session, one lens, format, exposure, focus, white balance
      | frames, media queue: Log 2 or Bayer RAW, each with its ISO, shutter and iris
      +--> Recorder ---------> clean take --> export queue --> export
      +--> PreviewRenderer: clip check on the Log values, then the look, then zebras
```

- Views never touch the camera API, so the whole screen also runs on fakes in the Simulator.
- **Recording has priority everywhere.** When the phone is busy or hot, the preview drops frames and simplifies its look, and exports wait. The recorder is never slowed to help them.

| Queue or actor | Runs | Rule |
| --- | --- | --- |
| Main actor | SwiftUI and `AppModel` | No camera calls, no file writes, no waiting on the GPU |
| `CaptureEngine` actor | Every `AVCaptureSession` and `AVCaptureDevice` call | Its own `DispatchSerialQueue` as executor |
| Media queue, serial, `.userInteractive` | Video and audio callbacks, `AVAssetWriter` appends | Under 2 ms a call. The recorder may wait up to 5 ms for the writer. Keeps no frame after returning, except what the writer or GPU retains |
| Render queue, serial, `.userInitiated` | Building Metal command buffers | At most 2 frames in flight. A third is dropped and counted |
| Small serial queues, `.utility` | Settings, logs, exports, drives, storage readings | Exports and photo developing pause during a take |

### Capture layouts

A layout is the set of outputs on the session (`CaptureLayout`).

| Layout | Outputs | Used for |
| --- | --- | --- |
| `singleStream` | One full-size 10-bit video data output for the recorder and the preview. With stabilization on, a second, preview-sized one for the screen | Log 2 in 16:9 and small open gate |
| `rawDual` | Bayer RAW for the recorder, and a preview-sized 4:2:2 output | ProRes RAW, our own Log |
| `movieFile` | `AVCaptureMovieFileOutput` and `AVCaptureVideoPreviewLayer` | Fallback when a writer path fails on the phone |
| `photo` | `AVCapturePhotoOutput` and one preview-sized video data output | Photo mode |

**The `movieFile` layout gives our renderer no frames.** The screen then shows Apple's preview layer with a small *Basic preview* label, and the picture may look flat, because it is Log. Looks, zebras, false color and the histogram are off, and their buttons say why. Recording, all manual controls, tap to focus and the framing guides work as usual.

## Repository

```text
project.yml                XcodeGen project: the only place for app name, bundle ID, version, build settings
App/
  ProCamApp.swift          entry point
  AppModel.swift           the one object the screens read
  AppEnvironment.swift     builds the real or the fake services
  Capture/                 CaptureEngine, formats, exposure, photo output, Camera Control
  Record/                  recorders, Pro Video Storage, own Log, recorded looks
  Render/                  preview, look renderers, film engine, scopes, Shaders/
  Photo/                   photo mode, RAW develop
  Finish/                  exports: queue, renderer, hold still
  Store/                   files, sidecars, settings, calibrations, LUTs, looks, drives
  UI/                      SwiftUI screens and controls
  Diagnostics/             phone test, calibration, report, log
  Support/                 Protocols.swift, Broadcaster, ScreenTurner, Fakes/, the exception shim
  Resources/               icon, LUTs/, looks.json, licences.json
Packages/CamCore/          pure Swift maths and logic, tested on Linux
Vendor/FilmEngine/         fetched by script, git-ignored except version.txt
AppTests/                  tests for the app target, run in the Simulator
scripts/                   build, check, fetch and report scripts
docs/                      status.md, mac-minutes.md, spec/
.github/workflows/         linux.yml, app.yml, film-engine.yml
```

**Where a new part goes.** `AppModel` holds one small model per feature. A new view goes into its place in `App/UI/Main/MainSlots.swift`: switches for what is drawn over the picture in `drawerTiles`, other rows of the drawer in `drawerRows`. Rows of the settings go into `SettingsScreen`. A new service goes into `AppEnvironment`, with a fake for the Simulator. `project.yml` picks up files by folder. `licences.json` and `looks.json` are lists: append an entry and keep the order.

## Coding rules

1. Swift 6 mode with complete concurrency checking. `@unchecked Sendable` only on types that wrap an Apple buffer or guard their state with a lock or one queue, with a comment naming which.
2. No `try!`, `as!` or `fatalError`, and no force unwrap outside tests. The one exception is `GPU` in `Protocols.swift`. The app shows an error and stays alive.
3. Every call that can raise an Objective-C exception goes through `ObjC.catching`. **iOS camera rules** lists them.
4. Every failure is logged with `Log`, because nobody can attach a debugger. An error a person can act on also reaches the screen in plain words.
5. Never guess a capability from the model name. Ask the device, and record the answer in the report.
6. Maths that doesn't need Apple's frameworks goes into `CamCore` with a Linux test.
7. A file copied or adapted from another project starts with a comment: source URL, commit, licence, what changed. Its notice goes into `App/Resources/licences.json` in the same commit.
8. Comments explain why, not what. No commented-out code.
9. Text on screen is in English and uses the words above.
10. New fields in saved files are optional, or older files can't be read. Only `AppSettings` fills gaps.
11. Commit messages start with the ID of the part, such as `WP-11: write ProRes through the sample recorder`.

Before a merge, bring the branch up to date with `main`, run `scripts/check-linux.sh`, and read the whole diff once more. The pull request names what only a Mac or the phone can check.

## Part IDs

The app was built in work packages. Their IDs live on in code comments, commits and these docs as names of parts.

| ID | Part | Where |
| --- | --- | --- |
| WP-00 | Project file, builds | `project.yml`, `scripts/`, `.github/` |
| WP-01, 02 | Shared types, CamCore, fakes | `Packages/CamCore/`, `App/Support/` |
| WP-03 | Exception shim, log, report, settings, folders | `App/Support/`, `App/Diagnostics/`, `App/Store/` |
| WP-10 | Capture engine | `App/Capture/` |
| WP-11 | Recorders, Pro Video Storage | `App/Record/` |
| WP-12 | Preview | `App/Render/Preview*` |
| WP-13 | Phone test | `App/Diagnostics/Bench*` |
| WP-14 | Bayer develop on the GPU | `App/Render/Bayer*` |
| WP-15 | Photo capture | `App/Capture/Photo*` |
| WP-20 | Dial | `App/UI/Dial/` |
| WP-21 | Main screen | `App/UI/Main/` |
| WP-22 | LUTs | `App/Render/Cube*`, `App/Store/LUT*`, `App/UI/Looks/` |
| WP-23 | Zebras, calibration | `App/Diagnostics/Calibrat*`, `App/UI/Calibration/` |
| WP-24 | Modes, framing guides | `App/UI/Modes/`, `App/UI/Overlays/` |
| WP-25 | Takes | `App/Store/Take*` |
| WP-26 | Camera Control button | `App/Capture/CameraControls.swift` |
| WP-30 | Film engine | `App/Render/FilmEngine*`, `Vendor/FilmEngine/` |
| WP-31 | Photo mode | `App/Photo/PhotoModel.swift`, `App/UI/Photo/` |
| WP-32 | RAW develop | `App/Photo/Develop*`, `App/Photo/Finisher*` |
| WP-40 | Live looks | `App/Render/LiveLook*` |
| WP-41 | Exports | `App/Finish/` |
| WP-42 | Look editor, saved looks | `App/UI/LookEditor/`, `App/Store/LooksModel.swift` |
| WP-43 | Histogram, false color, grid | `App/Render/Scopes*`, `App/UI/Scopes/` |
| WP-50 | Our own full-size Log | `App/Record/OwnLog*` |
| WP-51 | Look recorded into the file | `App/Record/BakedLook*` |
| WP-52 | Drives, high frame rates | `App/Store/ExternalDrive*` |
| WP-53 | Gate weave | `CamCore/Finish/GateWeave.swift` |
| WP-60 | Names, defaults, Log 2 export | across the app |
| WP-61 | One library | `App/UI/Library/` |
| WP-62 | Anamorphic look, *Hold still*, *Straighten lines* | `App/Render/LiveLook*`, `App/Finish/Steady*`, `CamCore/Steady/` |
| WP-63 | Flares, photo crops | `App/Render/Shaders/LiveLook.metal`, `App/Photo/` |
| WP-64 | Stabilization while recording | `App/Capture/`, `App/UI/Overlays/SteadinessRow.swift` |
| WP-65 | List of finished exports | `App/Finish/FinishViews.swift` |
