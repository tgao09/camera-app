# v1: test build

The first build isn’t a camera to shoot with. It proves the repository, the cloud build and the install, then answers on tony’s phone the questions nobody can answer from here. WP-02 is on this tab too, because many later packages lean on it.

## WP-00 Repo, project file, builds

**Goal:** a green cloud build of an app that shows its name and build number, and an install file tony can put on the phone.

**Needs** nothing. **Read** Build from Windows.

1. Copy everything under `spec/reference/` from the project’s Library (in a project thread that is /mnt/project-files/spec/reference/) into the repository root, on a new branch called main. The repository already has a branch, claude/project-thread-010h34, with a small cloud build test in CloudBuildCheck. Don’t carry that over. After pushing main, make it the default branch (gh api -X PATCH repos/tgao09/camera-app -f default\_branch=main), because the API only starts workflows that are on the default branch. If GitHub refuses, tell the coordinator and start builds by pushing mac/ branches. Put the exported spec, the 12 Markdown files one folder up, into `docs/spec/`.
2. Write `CLAUDE.md`, under 40 lines: where the spec is, the check command, the Mac minute rules, the coding rules by link.
3. Write `App/ProCamApp.swift` with a `WindowGroup` that shows “ProCam”, the version and the build number on black.
4. Write an empty `App/Support/ProCam-Bridging-Header.h`, one passing test in `AppTests/`, and `App/Resources/Assets.xcassets` with a plain 1024 x 1024 app icon that a small Python script draws: a dark square with a white ring.
5. `.gitignore`: `build/`, `*.xcodeproj`, `App/Support/Info.plist`, `Vendor/FilmEngine/*` except `version.txt`, `.build/`, `.swiftpm/`.
6. Write `docs/mac-minutes.md` and `App/Resources/licences.json` with the entry for HorizonCamera’s build script.
7. Run `linux.yml`, then `app.yml` with `ipa`. Fix what fails.

**Done when:** both workflows are green, the artifact holds an IPA whose `Payload/ProCam.app/Info.plist` has the camera text, the file sharing keys and the build number, and the IPA carries no `_CodeSignature`. *Phone:* it installs and opens.

## WP-01 Shared types, fakes, empty feature models

**Goal:** every later package compiles against the final names, and the app runs in the Simulator without a camera.

**Needs** WP-00. **Read** Shared contracts, Colour and clipping.

1. Keep `CamCore` as copied. Its 18 tests must pass on Linux.
2. Add `App/Support/Protocols.swift` as copied. Fix compile errors without changing names or meaning.
3. Write `AppEnvironment` with `static func live()` and `static func fake()`. **Shared contracts** has its shape. Until a real part exists, `live()` uses the fake for it. The Simulator and `--fake-camera` always use `fake()`.
4. Write `AppModel` and one empty model class for each row of the table in **Shared contracts**, each in its owner’s folder.
5. `FakeCamera`: 24 frames a second in `x420` at 1920 x 1080 with Apple Log 2 attachments. Contents: a horizontal ramp from code 0 to 1, a pure red patch, a patch exactly at the clip code for the current ISO, one a sixth of a stop under it, one at middle grey, and the frame number as 24 black or white squares. It answers every control request, clamps to the ranges of an iPhone 18 Pro wide lens (f/1.48 to f/4, ISO 55 to 5280), and updates the readout.
6. `FakeRecorder` counts frames and returns a `TakeResult` without writing a file. `FakeProStorage` starts at 40 GB, falls while recording, and refills in 2 seconds.

7) Write `App/UI/Main/MainSlots.swift` as **Shared contracts** shows it, a `FakePreview` that counts frames, and make `ProCamApp` build `AppModel` from `live()` or `fake()`.
8) On a real phone, show a red *Test parts* label with the names in `fakeParts` while that list isn’t empty. In the Simulator, show nothing.

**Done when:** Linux tests pass, one Mac build with `both` is green, and an `AppTests` test reads 10 frames from `FakeCamera` and checks the frame counter and the clip patch value.

## WP-02 The rest of CamCore

**Goal:** all remaining logic that needs no phone, tested on Linux.

**Needs** WP-01. **Owns** `CamCore/Files`, `Controls`, `Looks` and their tests.

1. **Names** (`Files/TakeName.swift`). Video: `A001_1530_24mm_LOG2.mov`, which is roll letter, three-digit take number, local time, focal length, kind. Kinds: `LOG2`, `OG`, `RAW`, `OWNLOG`, BAKED. Finished copy: same stem without the kind, plus `_LOOK-<look id without "film." or "cube.">`. Photo: `P0001_1530_24mm.dng` and `P0001_1530_24mm_LOOK-portrait400-print83.heic`. The next number is one more than the highest in that day’s folder. After 999 the roll letter moves on, and after Z999 comes Z1000. Dots and other special characters in a look ID become dashes, and a name that is already in the folder gets `-2`. The sidecar is the stem plus `.json`. `TakeName.next` makes the next name from the files in the folder.
2. **Sidecar** (`Files/TakeSidecar.swift`), Codable, with a `version` field starting at 1: the `TakePlan` and start time, the `TakeResult` (nil until the take has ended, so a crash leaves an unfinished record), app build, phone model and iOS version, calibration used, white balance, and a list of `{ptsSeconds, iso, shutterSeconds, aperture}` entries, one whenever a value changed during the take.
3. **Recording gate** (`Files/RecordGate.swift`): from `ProStorageState`, free disk space, mode and measured data rate, return `.ready(seconds)`, `.blocked(reason, fixes)` with the best fix first, or `.stopNow`. During a take, `seconds` is nil when the reserved space can’t be read: keep recording and count down from the last known value. Use the thresholds in *Pro Video Storage* in **iOS camera rules**. For files outside Pro Video Storage: refuse under 4 GB free, stop at 2 GB.
4. **Dial scales** (`Controls/DialScale.swift`): the ordered values, labels and major ticks for each control, cut to the lens’s ranges.
   - Iris: third stops from 1.4 to 4, with the lens’s true minimum and maximum as first and last entries. Labels `f/1.48`, `f/2.8`.
   - Shutter in video: angles 11.25, 22.5, 45, 72, 90, 120, 144, 172.8, 180, 216, 270, 360. In photo: third-stop speeds from the lens’s shortest to longest. Labels `180°`, `1/48`, `0.5 s`. A shutter entry’s value is always in seconds, and `otherLabel` holds the time for an angle and the angle for a time. Angles in photo mode count from 30 fps. `DialLabel` writes live readings the same way.
   - ISO: third stops from the lens’s minimum to maximum. Focus: 0 to 1 in steps of 0.005, major tick every 0.1. White balance: 2,500 to 10,000 K in steps of 100, and tint -50 to 50 in steps of 1.
5. **Exposure logic** (`Controls/ExposureLogic.swift`), pure functions:
   - `setting(_ control, to:, in: ExposureRequest)` and `toggleAuto(_ control, in:, readout:)`, with versions for focus and white balance. Leaving auto starts from the current readout, so the picture doesn’t jump.
   - `resolveExposure` is already there, in `Controls/ExposureResolution.swift`, with tests for a camera that refuses all-manual exposure. Leave it as it is.
   - The shutter angle stays the same when the frame rate changes, so the time changes: `changingFrameRate(_:from:to:)`.
6. **Cube files** (`Looks/CubeFile.swift`): parse and write `.cube`. 3D size 2 to 65, red fastest, `TITLE`, `DOMAIN_MIN`, `DOMAIN_MAX`, comments, blank lines, Windows line endings, up to 32 MB. A file with a 1D and a 3D table is refused with a clear message, and so are a 1D table alone, NaN, infinity, a wrong row count, values beyond ±65,504 (the texture’s limit), and unknown header entries, which may change what the numbers mean. Resolve’s `LUT_3D_INPUT_RANGE` counts as the domain. Add a tetrahedral `sample(r, g, b)` as the reference for the shader.
7. **Look catalog** (`Looks/LookCatalog.swift`): decode `looks.json`, drop invalid entries with a reason, keep order.

**Done when:** each point has tests, including: names roll from A999 to B001; the gate blocks at 1.9 GB and allows at 2.1 GB when 20 seconds need less than that; third-stop ISO values contain 100, 125, 160, 200; an identity cube returns its input within 1e-6.

## WP-03 Exception shim, log, report, settings, folders

**Goal:** failures leave evidence that reaches the agents.

**Needs** WP-01. **Read** Tests and report file.

1. Copy Jackdaw’s `ObjCCatch.h` and `.m`, import the header in the bridging header, and add `ObjC.catching(_ name: String, _ body: () -> Void) throws`. It logs the call’s name and the exception’s reason, then throws `ObjCError`.
2. `Log`: `Log.info`, `.warning`, `.error`, each with a category and key-value pairs. It writes JSON lines to `Documents/Reports/log-<yyyy-MM-dd>.txt` through one serial queue and to `os.Logger`. Errors flush at once, the rest every 2 seconds. Keep 14 days and at most 20 MB.
3. `AppFolders`: creates and returns the folders below. All paths go through it.
4. `ReportStore`: collects named sections as Codable values and exports one `.json` file in the format of **Tests and report file**, through a share sheet and into `Documents/Reports/`.
5. `SettingsModel`: a Codable struct saved to Application Support on change, with a `version`. An unreadable file is renamed to `settings-broken.json` and replaced with defaults.
6. A run marker file is written at launch and removed on a clean stop. Going to the background counts as a clean stop, because iOS ends apps there without a word, and coming back writes the file again. If it exists at launch, log `previousRunCrashed` and offer the report.

| Folder | Content |
| --- | --- |
| `Documents/Takes/2026-12-26/` | Takes, sidecars, finished copies |
| `Documents/Photos/2026-12-26/` | RAW files, finished photos |
| `Documents/LUTs/` | `.cube` files that tony drops in from Windows |
| `Documents/Reports/` | Logs and reports |
| `Application Support/` | `settings.json`, `calibration.json`, `queue.json`, `running.json` (the run marker), `LUTs/`, `Looks/` |

**Done when:** `AppTests` raise an `NSException` inside `ObjC.catching` and get a Swift error, a report round-trips through JSON, and a damaged settings file doesn’t stop the launch.

## WP-10 Capture engine

**Goal:** one actor that runs the camera in every layout and applies every manual control.

**Needs** WP-03. **Read** iOS camera rules, Shared contracts. **Owns** `App/Capture/` except `Photo*` and `CameraControls.swift`.

```swift
actor CaptureEngine: CameraControlling {
    private let queue = DispatchSerialQueue(label: "procam.camera", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    // init(settings:, storage:, recorderFactory: @escaping RecorderFactory)
    // Session, device and outputs are internal, not private: WP-15 and WP-26 extend this actor from their own files.
}
```

1. `FormatCatalog` turns each physical camera into `LensCapabilities` and picks formats by the table in **iOS camera rules**. It also exports the full raw list for the report.
2. `apply(_:layout:)` follows the 10 steps in *Configure the session*. With `layout == nil`, use the first entry that hasn’t failed on this iOS build. Order: Log 2 uses `singleStream`, then `movieFile`. RAW uses `rawDual`, then `movieFile`. Own Log uses only `rawDual`, and a take with `bakesLook` only `singleStream`: if that fails, hide the mode and say why. Remember failures in settings, keyed by mode and iOS build. A layout gets two tries before it counts as failed, and when a mode has two layouts and both failed, it starts over with the first. A layout named by the caller is neither remembered nor replaced. Heat, calls and storage never count against a layout.
   `FormatChoice.videoModes` in `CamCore` lists own Log too. `OwnLogOffer` (WP-50) decides who sees it.
   At the first `start()`, apply the video mode made of `defaultVideoSource` and `defaultFrameRate` from the settings, or the nearest one the 24 mm lens offers. No other package does this.
3. `FrameTap`, one delegate object per output, runs on the media queue. It reads `FrameInfo` from the frame’s Exif attachment, falls back to the device’s values, sets the `FrameKind`, reads `FrameColour` from the frame’s color tags once per format description, and calls every consumer. Consumers ignore kinds they don’t use. Frames that iOS drops go to a counter for the diagnostics. The recorder finds missing frames by their time stamps instead.
4. Audio frames go to the active recorder’s `consumeAudio`.
5. `select(_:)`: 24 to 48 and 100 to 200 only change `videoZoomFactor`, also during a take. Another lens rebuilds the session, and is refused during a take. In open gate and RAW, 48 and 200 are refused.
6. Exposure, focus and white balance follow *Exposure, focus, white balance*, including the newest-only queue and `resolveExposure` from `CamCore`. The snapshot’s `exposure` is what the camera accepted, and `exposureChange` holds the result whenever it differs from the request.
7. `startRecording(_:to:)` locks white balance if the mode is RAW, asks the `RecorderFactory` for a recorder, builds a `RecorderSetup` with writer settings made for that URL, and starts the recorder. If the recorder fails within the first 2 seconds, mark that layout failed, apply the next one, and report the error. Don’t restart the take by itself.
   A take that the engine ends itself puts its result in the snapshot’s `endedTake`, and a later `stopRecording` returns the same one.
   The recorder gets frames and sound before `start` returns and ignores them until it is armed. Sound keeps coming until its `stop` has returned. After `.failed` the engine calls `stop` once.
8. Pixels never rotate. `AVCaptureDevice.RotationCoordinator` gives the horizon-level angle. The recorder writes it as the track transform, frozen at the start of the take.
9. React to every row of *Heat, calls, background*.
10. `CameraModel` mirrors `snapshots()` on the main actor and exposes `setIris`, `setShutterAngle`, `setISO`, `setFocus`, `setWhiteBalance`, `tapFocus`, `select`, `apply`.

11) `previewSource` connects the session to an `AVCaptureVideoPreviewLayer` and disconnects it again. A layer that is still attached when the layout changes loses its connection. Only the `movieFile` layout uses it. The snapshot’s `layout` tells the screen which picture to show.
12) `diagnostics()` returns `CameraDiagnostics` for the bench and the report.

**Done when:** Mac build green, and `AppTests` drive the layout choice and the fallback order with a stubbed failure list. *Phone:* checks 1 to 4 of the bench.

## WP-11 Recorders and Pro Video Storage

**Goal:** a take on disk that matches what the sensor delivered, and never a silent loss.

**Needs** WP-03. **Read** iOS camera rules from *Record through the sample writer* on. **Owns** `App/Record/`.

1. `SampleRecorder` implements `TakeRecording` with `AVAssetWriter`, as in the snippet there. State lives on the media queue. States: idle, armed (waiting for the first video frame), writing, finishing.
2. Adapt the audio start, drain and stop from YouRec’s `CaptureSegmentWriter.swift`. Leave out its canvas scaling, silence padding and video holds.
3. `MovieFileRecorder` wraps `AVCaptureMovieFileOutput`: sets the codec after the commit, `movieFragmentInterval` 2 seconds, Pro Video Storage on for ProRes, and `metadata`. Treat an error whose `AVErrorRecordingSuccessfullyFinishedKey` is true as a good take with a warning.
4. `ProStorage` implements `ProStorageProviding` as in the *Pro Video Storage* table, with key-value observation of `busyReasons` and a 1-second poll during a take.
5. Status updates 4 times a second while recording. Timecode comes from recorded frames, not from a clock.
6. The result’s `bytes` comes from the finished file. Write the `TakeResult` even when a take fails, with the reason.
   The writer is asked for Pro Video Storage before the first frame, and once more when its inputs are there, in case iOS only knows by then.
7. If the writer refuses `usesProVideoStorage`, throw a clear error. Never quietly record ProRes without it: that take would stop within seconds.
8. ProRes data rates drive storage estimates. Export the measured bytes per second of each finished take to settings, by mode.

9) `App/Record/RecorderFactory.swift` chooses by the plan first and the layout second: `bakesLook` is WP-51’s recorder, `ownLogOpenGate` is WP-50’s, the `movieFile` layout is `MovieFileRecorder`, everything else is `SampleRecorder`.
10) Compare the first frame’s size with the mode’s width and height. If they differ, end the take with the reason `error: wrong frame size` and log both sizes. A scaled-down take must never look like a good one.

**Done when:** Mac build green. `AppTests` in the Simulator feed 48 synthetic `x420` frames and sound to `SampleRecorder` in HEVC, read the file back with `AVAssetReader`, and find 48 frames, 2 seconds, and Apple Log 2 in the format description. *Phone:* checks 5 to 9.

## WP-12 Preview renderer

**Goal:** the live picture with correct color, zebras and false color, at the camera’s frame rate, without ever delaying the recorder.

**Needs** WP-01. **Read** Colour and clipping. **Owns** `App/Render/Preview*` and `Shaders/Preview*`.

1. `CameraView`: a `UIViewRepresentable` around a view whose layer is a `CAMetalLayer` with `.bgr10a2Unorm`, Display P3 color space, `framebufferOnly = true`, `maximumDrawableCount = 3`, `allowsNextDrawableTimeout = true`.
2. `consume(_:)` runs on the media queue: keep only the newest frame in a lock-guarded slot, wake the render queue, return. Command buffers come from `GPU.previewQueue`. If 2 are in flight, count a skipped frame.
3. Wrap planes with a `CVMetalTextureCache`: `.r16Unorm` for luma, `.rg16Unorm` for chroma. Keep the `CVMetalTexture` objects alive until the command buffer completes, or frames tear.
4. **Base pass:** luma and chroma to R’G’B’ codes, log decode, AWG to P3, normal view. When a look is active, its `LookRendering` first draws into an `.rgba16Float` texture in linear P3, and the base pass reads that instead.
5. **Clip pass**, in the same fragment shader, always from the clean Log codes: red and amber stripes, or false color bands, per **Colour and clipping**. Thresholds for the frame’s ISO come in as a small uniform struct.
6. Fit the picture into the view with black bars, keep its shape, rotate 0 or 180 degrees to match the interface, and apply `desqueeze`. Publish the picture’s rectangle in view points, since taps and guides need it.
7. Photo and RAW preview frames aren’t Apple Log 2. Decode them by `frame.colour`. `FrameColour.linearRec2020` in `CamCore` is the reference the shader must match. Bind 8-bit planes as `.r8Unorm` and `.rg8Unorm`. Log an unknown tag once.
8. `func setLookRenderers(cube: (any LookRendering)?, film: (any LookRendering)?)` plugs in WP-22 and WP-30. Call `prepareLive` off the main thread when the size, look or `frame.colour` changes. When `encodeLive` throws `LookBusy`, keep the last picture for up to 500 ms, then draw the normal view until the look is ready. On any other error draw the normal view and show one banner.
9. On thermal level serious: half-size look texture and every second frame. Restore below it.

10) **Basic preview:** when the snapshot’s layout is `movieFile`, `CameraView` hides its Metal layer, shows an `AVCaptureVideoPreviewLayer` with `videoGravity = .resizeAspect`, and attaches it through `previewSource`. The picture rectangle for taps and guides is then `layerRectConverted(fromMetadataOutputRect: CGRect(x: 0, y: 0, width: 1, height: 1))`. Detach it before the layout changes.

```metal
// Preview.metal: the parts that must match CamCore.
constant float3x3 awgToP3 = float3x3(            // columns, so this is the table's matrix transposed
    float3( 1.3819790, -0.0641893, -0.0196064),
    float3(-0.1934716,  1.2537948, -0.0877925),
    float3(-0.1885074, -0.1896054,  1.1073990));

static float3 logCodes(float y16, float2 c16) {
    float y = (y16 * 65535.0 / 64.0 - 64.0) / 876.0;
    float2 c = (c16 * 65535.0 / 64.0 - 512.0) / 896.0;
    return float3(y + 1.4746 * c.y, y - 0.164553 * c.x - 0.571353 * c.y, y + 1.8814 * c.x);
}

static float3 logDecode(float3 p) {
    const float r0 = -0.05641088, c = 47.28711236, beta = 0.00964052;
    const float gamma = 0.08550479, delta = 0.69336945, pt = 0.2085553;
    float3 toe = sqrt(max(p, 0.0) / c) + r0;
    float3 body = exp2((p - delta) / gamma) - beta;
    return select(body, toe, p < pt);
}
// linear P3 = awgToP3 * logDecode(logCodes(y, c))
```

**As built, for the packages that use it:**

- `CameraView(model:onPictureRect:)` reports the picture’s rectangle in points of the view itself, on the main actor, for the Metal and the basic preview. It fills whatever space it gets, so at full screen these are screen points. In `landscapeLeft` the picture is turned by 180 degrees, so the camera’s origin is at the bottom right.
- `PreviewColour.h` holds the frame decode for all shaders, and `FrameDecode(colour)` in Swift fills its uniforms by running the `CamCore` functions. New shaders include the header instead of typing the numbers of the snippet above again. `PreviewTextures` wraps the two planes.
- Look textures are as large as the picture on the screen, never larger than the frame, with even sides, and half of that from thermal level serious on. A look that is drawn once stays on screen while the next one of the same size is prepared, unless `encodeLive` throws `LookBusy`.
- `.photoPreview` frames get red stripes from 253 of 255 and no amber. `.rawPreviewYCbCr` frames are turned into Log 2 codes first. `.bayer12` frames are ignored.
- A command buffer that a look was drawn into is always committed, so a renderer may count its frames with completion handlers. When `encodeLive` throws, the buffer is thrown away: add handlers only after everything that can throw.
- `PreviewStats.skipped` counts every frame that didn’t reach the screen, apart from the ones left out on purpose when the phone is hot.
- In the camera’s `previewSource`, WP-10 must cope with a layer that is still attached when the layout changes: the view detaches it only when the new snapshot arrives.
- While tests run, `CameraView` lays an image of the newest frame over the Metal layer five times a second, so screenshots show the picture.

**Done when:** `AppTests` render the `FakeCamera` frame offscreen in the Simulator and compare pixels: middle grey within 2 codes of 10, pure red lands on the expected P3 value, red stripes cover the clip patch, amber covers the patch a sixth of a stop under it, and neither touches grey. One small frame per transfer function matches `FrameColour.linearRec2020` within 0.01. *Phone:* check 10.

## WP-13 Test bench

**Goal:** tony taps through one guided list, about 20 minutes, and sends one file that answers every open question.

**Needs** WP-10, 11, 12, 14, 15, 23. **Read** Tests and report file. **Owns** `App/Diagnostics/Bench*`.

1. `BenchRunner` runs the 15 checks of **Tests and report file** in order. Each check is one type with `id`, `title`, `instruction`, `estimatedSeconds` and `run(context) async -> CheckResult`. One failing check never stops the rest.
2. The screen shows one instruction in plain words, a big Start button, live progress, and Skip. No camera terms without a short explanation.
3. Before the first check: battery at least 40%, not in Low Power Mode, at least 15 GB free, Pro Video Storage set up. Each unmet item says how to fix it. tony may go on anyway, and the report notes it.
4. Every take the bench makes is read back with `AVAssetReader`. Record: codec, dimensions, frame count, the gap between frames (minimum, average, maximum), color tags, whether the metadata survived, and the time from stop to file closed. Then delete the file unless *Keep clips* is on, which is the default for the first Log and RAW take.
5. The results decide defaults: proven layouts, measured data rates and calibrations are written to settings when the bench ends.
6. The last screen shows passed, failed and skipped, and one button, *Send report*.
7. The bench stays in the app for good, under Settings. Until WP-21 is merged, the app opens on it. After that the camera opens first, with one card that offers the bench until it has run once on this iOS version.

**Done when:** `AppTests` run the whole bench on the fakes and produce a report that decodes. *Phone:* check A in the overview.

**As built, for the packages that use it:**

- `model.bench` (`BenchRunner`) is the state. `BenchScreen` takes the place of the controls on the main screen, like the calibration, so the live picture stays visible. `model.bench.isOpen` turns the volume buttons and Camera Control off. Work in the background that uses the GPU should wait while it is true.
- A check is a type that conforms to `BenchCheck` and is listed in `BenchChecks.all`. `measure(_:)` notes values and problems in its `BenchContext`, and `run(_:)` turns them into a `BenchCheckResult`. To add a value, call `bench.note`.
- Every camera call of a check goes through `bench.camera { … }`. Skip cancels the check’s task, and a camera call in a cancelled task would leave the camera failed.
- The pass rules for takes are `BenchRules` in `CamCore/Bench`. `scripts/read_report.py` has the same numbers a second time, so change both.
- Results are saved in `bench.json` after every step. A check during which the app closed counts as failed, and the bench goes on with the next one. Results of another iOS build are dropped.
- When the bench ends, `LayoutVerdict.list` decides about the layouts: one that worked is remembered as proven, one that failed is only switched off if another one works for the same mode, and one with small flaws stays. The recorders save data rates and the calibration saves clip points by themselves.
- `BenchFile` also remembers the running take’s files and the switches of the live picture that check 10 changes. After a crash the next launch deletes the files and puts the switches back.
- Check 15 judges nothing before the app is in front again. The camera ends the take a moment after the lock, while the phone is still locked.
- Leaving the app during any check but 15 makes its result `unsure`. *Try again* repeats the last check. *Only the … that didn’t pass* runs just those again and keeps the other results, for after an update of the app.
- Finished copies and photo developing wait while the bench is open (`BenchRunner.holdOtherWork`), because they would spoil the speed values. Other work in the background has to do the same.
- Tests set `model.bench.tools`: `pace` shortens every measuring time, `calibrate` replaces the lamp.

## WP-14 Bayer develop on the GPU

**Goal:** turn a 4224 x 3024 packed RAW frame into Log 2 planes on the GPU, and measure how fast the phone does it.

**Needs** WP-01. **Read** *Our own Log from sensor data* in Colour and clipping. **Owns** `App/Render/Bayer*`, `Shaders/Bayer*`.

1. `BayerDeveloper.encode(commandBuffer:, raw: CVPixelBuffer, parameters:, into: CVPixelBuffer)`. `BayerParameters`, in `CamCore`, holds pattern, packing, black, white, gains, camera to AWG matrix and exposure factor. The size and pixel format of the output buffer pick full or quarter size and 4:2:2 or 4:2:0.
2. Metal has no texture format for `btp2`. Lock the buffer for reading and wrap its memory with `makeBuffer(bytesNoCopy:length:options:deallocator:)`, page-aligned. If Metal refuses, copy into a pooled shared buffer, and log which path runs. Unlock when the command buffer completes.
3. One compute kernel works on blocks of 8 x 2 pixels: unpack, normalize, white balance, clip, demosaic, color, exposure, encode, write. Use `float`: with the demosaic in `half`, a noise picture came out two codes off.
4. Output pools: `x422` for ProRes and `x420` for HEVC, made with `kCVPixelBufferMetalCompatibilityKey` and an IOSurface, planes written as `.r16Unorm` and `.rg16Unorm` with codes in the high 10 bits. Filter chroma horizontally 1-2-1 around the even columns. For 4:2:0 also average the two rows.
5. Quarter-size mode: average each 2 x 2 site group into one RGB pixel, with no demosaic. The output is Log 2 at half the width and half the height. This is the fallback preview for RAW modes.
6. `BayerBenchmark` runs frames from the live camera for a set time at 24 fps, optionally into a recorder that the caller has started, and reports GPU time per frame (median, 95th percentile), frames that missed their slot, thermal level over time, and battery used.

**Done when:** `AppTests` feed a synthetic `btp2` frame made in Swift and compare 1,000 random pixels with `malvar` and `AppleLog.encode` in `CamCore`: within 1 code. All four patterns are covered. *Phone:* check 12.

## WP-15 Photo capture

**Goal:** save 12MP Bayer RAW, 48MP ProRAW and 48MP HEIF exactly as the system delivers them.

**Needs** WP-10. **Read** *Photos* in iOS camera rules. **Owns** `App/Capture/Photo*`.

1. Extend `CaptureEngine` with the `photo` layout: `AVCapturePhotoOutput` plus one preview-sized `AVCaptureVideoDataOutput`. Replace the three places in `App/Capture/CaptureEngine*.swift` that throw `CameraError.notBuilt("Photo mode")`.
2. `PhotoProcessor` is the delegate, one per shot, kept alive in a dictionary by `uniqueID` until `didFinishCaptureFor`. It resumes one continuation exactly once, on success and on every error path.
3. Fill `CapturedPhoto`. Compare Exif shutter and ISO with the request to set `wasExposureChanged`.
4. CameraModel gets an isCaptureReady value for the shutter button. Allow a new shot while the last one is still processing when `photoOutput.captureReadiness` says ready. Show it as busy otherwise.
5. If a wanted size or RAW type isn’t offered by the lens, throw an error that names the nearest one that is, and let `LensCapabilities.photoModes` hide it from then on.
6. Adapt from Lucent’s `CameraService.swift`, with credit.
7. `PhotoFiles` reserves a name for each shot and writes the photo and its `PhotoSidecar`, which lives in `CamCore/Files`. WP-13, 31 and 32 use both.

**Done when:** Mac build green. *Phone:* check 13.
