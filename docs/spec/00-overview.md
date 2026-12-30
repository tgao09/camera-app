# iPhone camera app: tech spec

Dec 26, 2026 · @tony

This spec turns the [build plan](https://claude.ai/artifact/WZPsBeL53xy55ZNa7mmRQJ) into 28 work packages that build agents can finish without reading anything else. No camera code has run on tony’s phone yet, so everything about the iPhone 18 Pro below comes from Apple’s iOS 27.3 headers, other apps’ code and published tests. The v1 test build exists to replace those assumptions with measurements.

## The app

A private camera app for one phone, tony’s iPhone 18 Pro. Working name: ProCam. It has two modes on one screen.

- **Video:** records clean Apple Log 2 in ProRes 422 LT (HQ on request) through Pro Video Storage, or full-size open gate ProRes RAW. The screen shows a LUT or film look and zebras that match the sensor’s real clip point. The file stays untouched, and a finished copy with the look is rendered afterwards.
- **Photo:** saves 48MP ProRAW or HEIF, or 12MP plain Bayer RAW, plus a finished picture with a film look. Nothing goes to the camera roll unless tony shares it there.
- **Controls:** iris, shutter, ISO, focus and white balance by hand, each with an auto setting.
- **Files:** land in the app’s own folder, visible in the Files app and in Apple Devices on Windows.

**Not in scope:** iPad, Android, the front camera, streaming, cloud sync, accounts, analytics, the App Store, and any other iPhone. The app may refuse to run on a phone without Pro Video Storage, with a clear message.

## How to use this spec

A build agent gets one work package ID and works in this order:

1. Read this tab and **Shared contracts** in full.
2. Read the work package, then the tabs it names. **iOS camera rules** is required for anything that touches the camera.
3. Check the table under *Work packages* that everything it depends on is merged.
4. Create only the files the package owns, then connect your part as the table under Plugging in says. Any other change to another package’s file needs a reason in the summary.
5. Finish when every numbered requirement and every check in the package passes and the real part is plugged in. State which checks need tony’s phone and stay open.

**Must** is a requirement. **Should** may be skipped with a stated reason. **Verify on phone** marks a guess that only the test build can settle, and always comes with a fallback. When this spec and Apple’s current header disagree, the header wins, and the agent corrects the spec in the same commit.

The agents work on Linux and tony has a Windows laptop, so nobody has a Mac. **Build from Windows** explains how code is compiled, checked and installed anyway.

## Decisions

These are settled for building. tony is away and asked for as much as possible to be built meanwhile, so the four marked *tony’s call* use the recommendation. Each can be switched later without rework.

| Topic | Decision | Why |
| --- | --- | --- |
| Language | Swift 6 language mode, SwiftUI, Metal. Objective-C only for the exception shim, C++ only inside the film engine | The camera API throws Objective-C exceptions that Swift can’t catch |
| Target | iOS 27.0 deployment, Xcode 27.2 with its iOS 27.2 SDK, which a test build on GitHub has already used | Iris control and Pro Video Storage are new in iOS 27 |
| Recording path | `AVCaptureVideoDataOutput` into `AVAssetWriter`, one stream shared with the preview | Avoids the reported ProRes failure when a movie output and a data output run together. `AVCaptureMovieFileOutput` is built too, as the measured fallback |
| Lenses | Physical cameras only, one at a time, never the combined virtual camera | iOS can’t swap lenses or shift exposure mid-shot |
| Log | Apple Log 2 only | One curve and one gamut to get right |
| Film model | Reuse the Apache-2.0 film engine Vogel from `fotufilm-engine`, behind our own protocol | It already does everything the plan wanted to write by hand, for live video and stills. See **Film engine** |
| Other outside code | Copied in small, credited files from MIT projects. No package dependencies in v1 or v2 | See **Reuse register** |
| Stabilization | Apple's own while recording, off by default (WP-64). Exports can hold still (WP-62) | tony, 27 Dec: "just use apple's native stabilization with a tripod addon when exporting" |
| Repo | `tgao09/camera-app`, private | tony’s choice |
| Apple account (*tony’s call*) | Free Apple ID through Sideloadly for v1 | Costs nothing. The first build shows whether Pro Video Storage works with it |
| Default photo (*tony’s call*) | 48MP ProRAW | tony asked for full resolution |
| Looks on video (*tony’s call*) | Clean take, finished copy afterwards | The look stays changeable |
| Working name (*tony’s call*) | ProCam, set in one place in `project.yml` | Renaming is a one-line change |

## Where this differs from the build plan

- **RAW preview:** the plan says Apple has no ready-made preview for ProRes RAW. The iOS 27 headers do offer one. A second video output with `deliversPreviewSizedOutputBuffers` gives small 4:2:2 frames, so we don’t have to develop RAW just to frame a shot.
- **Film model:** the plan wanted one written from scratch with no outside code. Reusing Vogel saves most of versions 3 and 4 and has a license that allows it. If its build fails, our own LUT renderer carries the looks.
- **Codec list:** Apple reports only ProRes for Log 2 in 4:2:2. HEVC Log 2 is therefore recorded in 4:2:0 10-bit. The camera format behind it may be 4:2:2, because this phone offers Log 2 in no other (tab 02).
- **Clip knee:** still two numbers per channel, but fitted separately for red, green and blue.

## Architecture

*Diagram: The look never touches the recorded file (One frame's path through the app)*

Screen and AppModel · main actor · SwiftUI views read one AppModel. Taps and dial moves become requests; readouts come back as snapshots. · Views never touch the camera API, so the whole screen also runs on fakes in the Simulator.\
CaptureEngine · camera actor · Owns the session, one physical lens, format, exposure, focus · and white balance. The only code that calls the device.\
Frames · media queue · 10-bit Log 2 or Bayer RAW, · each with its ISO, shutter · and iris\
Recorder · Writes the frame untouched · as ProRes, ProRes RAW or · HEVC, and counts drops\
PreviewRenderer · GPU · Clip check on the Log values, · then the look, then zebras · on top. May skip frames\
Clean take · Through Pro Video Storage · into Documents/Takes\
Look renderer · A .cube LUT or the film engine, · same code live and finished\
Finishing queue · Reads the take back later, · paused while you record\
Finished copy · A second file, with the full · look, beside the take

Recording has priority everywhere. When the phone is busy or hot, the preview drops frames and simplifies its look, and the finishing queue stops. The recorder is never slowed to help them.

| Queue or actor | Runs | Rule |
| --- | --- | --- |
| Main actor | SwiftUI and `AppModel` | No camera calls, no file writes, no waiting on the GPU |
| `CaptureEngine` actor | Every `AVCaptureSession` and `AVCaptureDevice` call | Runs on its own serial `DispatchSerialQueue` through a custom executor, as Apple’s AVCam sample does |
| Media queue, serial, `.userInteractive` | Video and audio callbacks, `AVAssetWriter` appends | Under 2 ms a call. The one exception is the recorder, which may wait up to 5 ms for the writer. Keeps no frame after returning, except what the writer or GPU retains |
| Render queue, serial, `.userInitiated` | Building Metal command buffers | At most 2 frames in flight. A third is dropped and counted |
| File queue, serial, `.utility` | Moves, sidecar files, checksums | Never runs during a take |

Three capture layouts cover video, and WP-13 measures all of them on the phone. Photo mode uses a fourth, called `photo`: `AVCapturePhotoOutput` plus one preview-sized video data output.

| Layout | Outputs on the session | Used for |
| --- | --- | --- |
| `singleStream` | One video data output, full size, 10-bit 4:2:2. Feeds the recorder and the preview | Log 2 in 16:9 and small open gate |
| `rawDual` | Video data output A with Bayer RAW for the recorder, output B with preview-sized 4:2:2 | ProRes RAW open gate, later our own Log |
| `movieFile` | `AVCaptureMovieFileOutput` plus `AVCaptureVideoPreviewLayer` | Fallback if a writer path fails on the phone |

**The `movieFile` layout gives our renderer no frames.** The screen then shows Apple’s `AVCaptureVideoPreviewLayer`. WP-10 connects it through `previewSource`, and the `CameraView` from WP-12 hosts it. The picture may look flat, because it is Log. Looks, zebras, false color and the histogram are off, their buttons are dimmed, and a small label says *Basic preview*. Recording, all manual controls, tap to focus and the framing guides work as usual.

## Repository layout

```text
camera-app/
  project.yml                  XcodeGen project: the only place for app name, bundle ID, version, build settings
  CLAUDE.md                    short pointer: read docs/spec/ first, then the build rules below
  App/
    ProCamApp.swift            entry point, scene, permission flow
    AppModel.swift             the one object the screens read
    AppEnvironment.swift       builds real or fake services
    Capture/                   CaptureEngine, formats, exposure, photo output
    Record/                    SampleRecorder, MovieFileRecorder, ProStorage
    Render/                    PreviewRenderer, look renderers, Shaders/*.metal
    Photo/                     develop and finish
    Finish/                    finishing queue for video
    Store/                     files, sidecars, settings, calibration, LUT library, looks
    UI/                        SwiftUI screens and controls
    Diagnostics/               test bench, report, log
    Support/                   Protocols.swift, Fakes/, ObjC shim, bridging header
    Resources/                 assets, looks.json, licences.json
  Packages/CamCore/            pure Swift, builds and tests on Linux
  Vendor/FilmEngine/           fetched by script, git-ignored except version.txt
  AppTests/                    tests for the app target
  scripts/                     build, package, fetch and check scripts
  docs/spec/                   this spec, exported to Markdown
  .github/workflows/           linux.yml, app.yml, film-engine.yml
```

## Coding rules

1. Swift 6 mode with complete concurrency checking. `@unchecked Sendable` only on types that wrap an Apple buffer or guard their state with a lock or one queue, with a comment naming which.
2. No `try!`, no `as!`, no force unwrap outside tests. The app shows an error and stays alive.
3. Every call that can raise an Objective-C exception goes through `ObjC.catching` from WP-03. **iOS camera rules** lists them.
4. Every failure is logged with `Log` from WP-03, because nobody can attach a debugger. An error a person can act on also reaches the screen in plain words.
5. Never guess a capability from the model name. Ask the device, and record the answer in the report.
6. Maths that doesn’t need Apple’s frameworks goes into `CamCore` with a Linux test.
7. A file copied or adapted from another project starts with a comment: source URL, commit, licence, what changed. Its notice goes into `App/Resources/licences.json` in the same commit.
8. Comments explain why, not what. No commented-out code, no TODO without a package ID.
9. Text on screen is in English and uses words from this spec: iris, shutter, ISO, focus, take, look.
10. Commit messages start with the package ID, such as `WP-11: write ProRes through the sample recorder`.

## Work packages

Each package owns its files, so packages in the same wave can run at the same time in separate branches. *Needs* lists what must be merged first.

| ID | Package | Needs | Owns |
| --- | --- | --- | --- |
| WP-00 | Repo, project file, builds | nothing | `project.yml`, `scripts/`, `.github/`, `CLAUDE.md`, `App/ProCamApp.swift` |
| WP-01 | Shared types, fakes, empty feature models | 00 | `CamCore/Contracts`, `Colour`, `Video`, `App/Support/Protocols.swift`, `Fakes/`, `AppModel.swift`, `AppEnvironment.swift` |
| WP-02 | The rest of CamCore | 01 | `CamCore/Files`, `CamCore/Controls`, `CamCore/Looks` |
| WP-03 | Exception shim, log, report, settings, folders | 01 | `App/Support/ObjC*`, `App/Diagnostics/Log*`, `Report*`, `App/Store/AppFolders.swift`, `SettingsModel.swift` |
| WP-10 | Capture engine | 03 | `App/Capture/`, except the files WP-15 and WP-26 own |
| WP-11 | Recorders and Pro Video Storage | 03 | `App/Record/` |
| WP-12 | Preview renderer | 01 | `App/Render/Preview*`, `Shaders/Preview*` |
| WP-13 | Test bench | 10, 11, 12, 14, 15, 23 | `App/Diagnostics/Bench*` |
| WP-14 | Bayer unpack and develop on the GPU | 01 | `App/Render/Bayer*`, `Shaders/Bayer*` |
| WP-15 | Photo capture | 10 | `App/Capture/Photo*` |
| WP-20 | Dial and manual controls | 02 | `App/UI/Dial/` |
| WP-21 | Main screen | 01 | `App/UI/Main/` |
| WP-22 | LUTs, live | 02, 12 | `App/Render/Cube*`, `Shaders/Cube*`, `App/Store/LUT*`, `LooksModel.swift`, `App/UI/Looks/` |
| WP-23 | Zebras and calibration | 10, 12 | `App/Diagnostics/Calibrat*`, `App/Store/CalibrationStore.swift`, `App/UI/Calibration/` |
| WP-24 | Open gate and framing guides | 10, 11, 21 | `App/UI/Overlays/`, `App/UI/Modes/` |
| WP-25 | Take flow, files, storage safety | 02, 10, 11 | `App/Store/Take*`, `App/UI/Library/` |
| WP-26 | Camera Control button | 10, 20 | `App/Capture/CameraControls.swift` |
| WP-30 | Film engine | 00, 01 | `Vendor/FilmEngine`, `film-engine.yml`, `App/Render/FilmEngine*`, App/Resources/looks.json |
| WP-31 | Photo mode and screen | 15, 21 | `App/Photo/PhotoModel.swift`, `App/UI/Photo/` |
| WP-32 | RAW develop and finish | 15, 22, 30 | `App/Photo/Develop*`, `Finisher*`, `Shaders/Develop*` |
| WP-40 | Film look live on video | 22, 30 | `App/Render/LiveLook*` |
| WP-41 | Finishing queue | 25, 30, 40 | `App/Finish/` |
| WP-42 | Look library, sliders, LUTs on photos | 22, 32 | `App/UI/LookEditor/`, `App/Resources/looks.json` |
| WP-43 | Histogram, false color, grid | 12, 21 | `App/Render/Scopes*`, `Shaders/Scopes*`, `App/UI/Scopes/`, `CamCore/Scopes/` |
| WP-50 | Own Log, full-size open gate | 13, 14, 25 | `App/Record/OwnLog*` |
| WP-51 | Baked-in looks | 40, 50 | `App/Record/BakedLook*` |
| WP-52 | External SSD, 4K 60 to 120 | 25 | `App/Store/External*` |
| WP-53 | Gate weave, desqueeze | 41 | `App/Render/Weave*` |

### Waves

| Wave | Start together | Starts when |
| --- | --- | --- |
| 0 | WP-00, then WP-01, by one agent | Now |
| 1 | WP-02, 03, 12, 14, 21, 30 | WP-01 is merged and the first cloud build is green |
| 2 | WP-10, 11, 20, 22, 43 | Their own needs are merged |
| 3 | WP-15, 23, 24, 25, 26, 40 | WP-10 and WP-11 are merged |
| 4 | WP-13, 31, 32, 41 | WP-15 and WP-25 are merged |
| 5 | WP-42, 50, 52, 53, then WP-51 | Wave 4 is merged and one install file has been built |

WP-13 is the test build itself and waits for six others, so merge WP-10, 11, 12, 14, 15 and 23 before polishing anything else. Later waves may be built before tony has run the test build: every path that depends on phone results has a safe default and a switch.

**Shared files.** `project.yml` picks up new source files by folder, so nobody edits it to add a file. `licences.json` and `looks.json` are lists: append an entry and keep it sorted. Each feature has its own model class, so `AppModel.swift` rarely changes.

### Merging

1. One branch and one pull request per package, named like `wp-11-recorders`.
2. Before opening it, bring the branch up to date with `main` and run `scripts/check-linux.sh`.
3. The description lists each numbered requirement as done, or says why not, and names the checks that wait for the phone.
4. Claude maintains this repository. Merge once `linux.yml` is green and another agent has read the diff against the package. Nobody waits for tony.
5. After a wave is merged, one agent starts one Mac build, fixes what the compiler finds across all packages, and records the minutes. The next wave may start from `main` while that runs.
6. A package that needs something its *Needs* don’t provide uses the fake, writes down what is missing, and goes on. It doesn’t build the other package’s part.

### Plugging in

WP-01 creates every file in this table with fakes and empty views. The package that builds a part also connects it, in the same pull request. These edits to another package’s file are always allowed, and **no package is done without them**.

| Place | What goes in | By |
| --- | --- | --- |
| `App/AppEnvironment.swift`, `live()` | The real part instead of its fake, and its name removed from `fakeParts` | `camera`: WP-10. `recorderFactory`, `proStorage`: WP-11. `preview`: WP-12. `cubeLooks`: WP-22. `filmLooks`: WP-30. WP-40 then puts its pipeline in both look places |
| `App/Record/RecorderFactory.swift`, made by WP-11 | One case per kind of recorder | WP-11, then `OwnLogRecorder`: WP-50, the same with `BakedLookFrames`: WP-51 |
| `App/UI/Main/MainSlots.swift` | Your view instead of `EmptyView()` in the function with its name | `picture`: WP-12. `dial`: WP-20. `looksButton`, `looksSheet`: WP-22. `overlays`: WP-24, 43. `modes`: WP-24. `library`: WP-25. `blockedActions`: WP-25. `photoControls`, `photoThumbnail`: WP-31. `lookEditor`: WP-42 |
| `MainSlots.drawerRows`, `MainSlots.settingsRows` | One row per feature | WP-13, 22, 23, 24, 25, 31, 32, 41, 43, 50, 51, 52, 53 |
| `App/AppModel.swift` | Whatever your model needs from the environment or from another model, passed in at `init` | Every package with a model |

Two checks catch a forgotten connection. `scripts/check-linux.sh` lists the fakes that `live()` still uses, and fails on any once WP-13 is in the app. On a real phone, the app shows a red *Test parts* label with the names in `fakeParts`, and the report file lists them.

## Phone checks

Only tony can run the camera. These checks don’t stop the agents from building. They decide which paths the app may trust, and until then each setting uses the default in the last column.

| Check | What tony does | What it settles | Default until then |
| --- | --- | --- | --- |
| A. Test build, about 20 minutes | Installs the app, runs the guided bench, sends the report file | Pro Video Storage on a free Apple ID, which capture layout records without drops, RAW open gate, clip points, own-Log speed | `singleStream` with automatic fallback, clip model 3.2 stops and ISO 400, own Log hidden |
| B. Video camera | Shoots one scene in Blackmagic and in ProCam, compares both files | Color tags, exposure match, zebras | tony keeps Blackmagic for important work |
| C. Photo camera | Shoots ten photos and names the good ones | Film look strength, develop settings | Values in **Film engine** |
| D. A normal day | Uses it and notes what annoys them | Heat, battery, the layout of the screen | None needed |

What only tony can do: install the app from their Windows laptop, sign in to Sideloadly with an Apple ID, turn on Developer Mode, reserve Pro Video Storage in Settings, run the four checks, and pay for more cloud Mac time if the free 190 minutes a month run out.
