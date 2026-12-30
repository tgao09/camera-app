# Shared contracts

The types themselves are in the code and aren't repeated here. This tab says where they are, which rules hold for all of them, and what each part promises to its callers.

| Types | File |
| --- | --- |
| Lenses, focal stops, frame rates, codecs, video and photo modes | `CamCore/Contracts/Modes.swift` |
| Exposure, focus and white balance requests, readouts, `LensCapabilities` | `CamCore/Contracts/Controls.swift` |
| `FrameInfo`, `TakePlan`, `TakeResult`, `FramingGuide`, `Look`, `FilmSettings`, `LookEffects` | `CamCore/Contracts/Takes.swift` |
| `FrameColour`, how to read a frame | `CamCore/Contracts/FrameColour.swift` |
| `CameraDiagnostics`, `FormatRecord` | `CamCore/Contracts/Diagnostics.swift` |
| `LensCalibration`, `ClipModel`, `ClipCurve` | `CamCore/Colour/` |
| `Steadiness`, `FormatChoice` | `CamCore/Capture/` |
| Sidecars, names, recording gate, `RecordPlace` | `CamCore/Files/` |
| `FinishJob`, `FinishPreset`, `FinishQueue`, `FinishedExport` | `CamCore/Finish/FinishJob.swift` |
| Protocols between modules, `CameraSnapshot`, `CaptureLayout`, `GPU` | `App/Support/Protocols.swift` |
| Settings | `App/Store/SettingsStore.swift` |

`CamCore` stands for `Packages/CamCore/Sources/CamCore`.

## Rules for all shared types

- `CamCore` is a pure Swift package. It builds on Linux and holds no Apple camera types. Of Apple's frameworks only CoreGraphics is allowed, behind `#if canImport`.
- Everything crossing a queue is `Sendable`. Types that wrap Apple buffers are `@unchecked Sendable` and immutable after creation.
- Units are in the name or fixed here: seconds, stops (EV), Kelvin, bytes, pixels. Log code values are 0 to 1, where 0 is 10-bit code 64 and 1 is code 940.
- Linear light uses 1.0 = 100% reflectance, so 18% grey is 0.18 and Apple Log tops out at 12.0.
- Focus points are 0...1 in sensor space, (0,0) at the top left with the phone sideways and its home side right. `ScreenTurn` in `CamCore/Layout` holds how the phone is held, and turns places on the screen into places on the sensor. Lens position is 0 near to 1 far.
- **A new field in a type that is saved to disk must be optional.** Swift's own `Codable` refuses older files otherwise. That is why `anamorphic`, `flareTint` and `flareHue` in `FilmSettings` and `LookEffects` are computed from optional storage.
- Raw values of saved enums never change. `FramingGuide.r4x5` isn't offered any more, but old takes have it.

## App state

`AppModel` is the only object SwiftUI views read. It owns the parts from `AppEnvironment` as protocol types, starts and stops the camera with the scene phase, turns the models into one `PreviewSettings` value whenever something changes, hands frames to the preview and scopes, and shows one banner. Each feature has its own small `@MainActor @Observable` model:

| Property | File | Holds |
| --- | --- | --- |
| `camera` | `Capture/CameraModel.swift` | The latest `CameraSnapshot`, and one method per control. Setters take a `Setting`, where `.auto` gives the value back to the camera |
| `dial` | `UI/Dial/DialModel.swift` | Which value has the dial, and its position |
| `drive` | `Store/ExternalDriveModel.swift` | The connected drive, and where takes go |
| `takes` | `Store/TakesModel.swift` | Record state, seconds left, why recording is blocked, every take |
| `looks` | `Store/LooksModel.swift` | All looks, the active one for video and for photo, moved sliders |
| `baked` | `Record/BakedLookModel.swift` | The switch *Record the look into the file*, in memory only |
| `calibration` | `Diagnostics/CalibrationModel.swift` | One `LensCalibration` per lens, progress of a run |
| `photo` | `Photo/PhotoModel.swift` | Photo mode, the newest 2,000 photos, pending develops |
| `scopes` | `Render/ScopesModel.swift` | Histogram, and which overlays are on |
| `finish` | `Finish/FinishModel.swift` | The export queue and the finished exports |
| `screen` | `UI/Main/MainScreenModel.swift` | What is open, the record button, the focus box |
| `settings` | `Store/SettingsModel.swift` | Everything that survives a relaunch |
| `report` | `Diagnostics/ReportModel.swift` | The offer after a crash, and the report file |
| `bench` | `Diagnostics/BenchRunner.swift` | The phone test |

`AppEnvironment.current()` returns `live()` on a phone. In the Simulator and with `--fake-camera` it returns `fake()`, where the camera, the recorder, Pro Video Storage and the drive are fake and everything else is real. `fakeParts` names them. On a real phone the app shows a red *Test parts* label if that list isn't empty, and `check-linux.sh` fails if `live()` uses a fake.

## Helpers for everyone

- `BannerModel` (`model.banner`): `show(_ text:)`, `show(_ error:)`, which also logs, and `show(_:action:)` with a button.
- `model.addFrameConsumer(_:)` and `removeFrameConsumer(_:)` for something that wants frames for a while. Don't call `setConsumers` on the camera.
- `Broadcaster<Value>`: the latest value plus any number of `AsyncStream`s, from any queue. A listener that ends never takes the lock a sender holds, or both would wait forever.
- `Log.info`, `.warning`, `.error(_ category:, _ message:, _ values:)`, from any queue.
- `try ObjC.catching("name of the call") { … }` returns what the call returns, or logs and throws `ObjCError`.
- `AppFolders`: one throwing function per folder and file, which creates the folder if needed. Use `environment.folders`, so tests get temporary ones.
- `SettingsStore` (`environment.settings`) for other queues: `value`, `stream()`, `update { }`. Screens use `model.settings`. To add a setting, add a `var` with a default to `AppSettings`. Older files keep loading. To change an old choice once, raise `AppSettings.currentVersion`.
- `DeviceInfo.model`, `.iosBuild` and `.freeBytes()`. What the app remembers about capture layouts is kept under `DeviceInfo.layoutKey`. Raise the number at its end when a way of recording is fixed, so that phones where it failed try it again.
- `DrawerRow` opens something, `DrawerToggle` switches something. `locksDuringTake` and `usesLiveFrames` dim them when they can't work. Other buttons that need live frames get `.needsLiveFrames(model)`.
- `MainLayout` in `CamCore/Layout` holds the rectangle of every place on the main screen. A Linux test proves that nothing overlaps, so change a place there and not in a view.
- `ChoiceChip` is one of a few short choices in a line, `LookChip` one look in a strip.

## What each part promises

### Camera (WP-10, 15, 26, 64)

- `apply(_:layout:)` without a layout uses the best one known to work on this phone. A layout named by the caller is neither remembered nor replaced.
- `snapshot.exposure` is what the camera accepted, and `exposureChange` is set when that differs from the request.
- `endedTake` holds a take that the camera ended by itself, because of heat, a call or an error. `stopRecording` returns it once more.
- `set(steadiness:)` sets the session up again. `snapshot.isSteadied` says whether the current mode really is steadied.
- `capturePhoto(mode)` needs the camera in `.photo(mode)` already, or throws `modeChanged`. It returns when the file is ready. The next call may start as soon as `model.camera.isCaptureReady` is true. Every call ends with a photo or an error, at the latest 30 seconds after the shutter fired.
- Changing the mode or lens, or leaving the app, first waits up to 10 seconds for photos in progress.
- A photo mode that a lens turns out not to offer throws `photoNotOffered` with the nearest one, and disappears from `capabilities.photoModes` until the next launch.
- `CameraButtonModel` passes the actions of the Camera Control button on to the same models the screen uses.

### Recorders (WP-11, 50, 51)

- `Recorders.factory(settings:storage:calibrations:luts:)` returns a new recorder for every take: `OwnLogRecorder` with `BakedLookFrames` for a recorded look, `OwnLogRecorder` with `OwnLogFrames` for own Log, `MovieFileRecorder` for the `movieFile` layout, otherwise `SampleRecorder`.
- `start` returns when the recorder is armed. Frames and sound that arrive before are ignored.
- When a take breaks, the status becomes `.failed(text)` and stays that way. The file is only closed by `stop(reason:)`, so call it then too. Its result has `endReason` `error: …`.
- Keep sending sound until `stop` has returned.
- `droppedFrames` counts the holes between time stamps plus the frames the writer wasn't ready for.
- A take without a single frame returns `error: no frames` and leaves no file. A writer that takes no frame for a second ends the take with `error: writer too slow`.
- `ProStorage.state` is `.busy` until its first reading. A new kind of recorder calls `takeStarted()` and `takeEnded()` on it, which turns the reading once a second on and off. `replenish()` is called by the take flow, not by the recorder. `refillProblem` is iOS's reason when that failed.
- `OwnLogRecorder` records what a `TakeFrameMaking` draws. That one names the camera frames it wants, gives the size and settings in `prepare(for:)`, and encodes one picture in `encode(_:into:commands:)`, with the color tags attached. Throwing `RecordError.cannotKeepUp` ends the take and keeps the file.

### Takes and drives (WP-25, 52)

- `TakeCoordinator` is the only code that starts and stops takes of the person. The phone test may do it itself while `takes.status` is `.idle`.
- `FinishModel.takeFinished(_:)` gets every take that has a picture and a file, also those recovered after a crash, but never one on a drive.
- A file that isn't complete yet needs a name that starts with a dot, which the library leaves out. Call `takes.reload()` when it is done, and not during a take.
- `TakesModel.setLook` changes the look in the sidecar. The movie is never touched.
- `model.drive.place(for:)` says where a take goes, and `modes(of:)` what can be chosen right now. Use it instead of `capabilities.videoModes` wherever a person picks a mode: ProRes above 30 fps (`LensCapabilities.driveModes`) only works on a drive.
- `LibraryTake.drive` is set for a take on a drive. Its `movie` can't be read then.
- `TakePlan.usesProStorage` is false on a drive, also for ProRes.
- `TakePlan.isTooHot(at:)` knows the mode and the look. Use it for a running take.

### Photos (WP-31, 32)

- `model.photoFiles` is the one `PhotoFiles` of the app. Call `reserve(_:)` when the shutter is pressed and `save` when the photo arrives, off the main thread. Hold a `BackgroundTime` until `save` has returned.
- A photo is named by the URL of its sidecar, and the sidecar on disk is the truth. Change it only through `photoFiles.change`, which throws when the photo was deleted, then call `photoFinisher.photoChanged(_:)`.
- `needsFinishing` compares `look` and `framing` with what was made last, so a change survives a restart. `finished.look` is the look that was asked for, even when a baked LUT stood in for it.
- `photoFinisher.isBusy` is true while photos wait or are being developed. Exports wait for it.

### Looks (WP-22, 30, 40, 42, 60)

- `looks`, `videoLook`, `photoLook` and `active` have the moved sliders in them. Pass such a look on as it is.
- `looks` has every look, `bar` only the ones the person added. A screen that offers looks for something shows `looks(with: its look)`: the bar, and that look in front when it isn't in the bar. `LookBar` in `CamCore` keeps the order.
- `move(_:to:)` while a finger drags a slider, `endMove()` when it lifts. `LookSlider` has names, ranges and steps. `usefulSliders` leaves out flare sliders that would do nothing. `worksForPhotos` is false for gate weave and the anamorphic sliders.
- `Look.log(_:)` keeps only the light effects, for a Log 2 export. `Look.forPhotos` takes out what photos don't have.
- One `LiveLookPipeline` is in both look places of the preview. Whoever renders beside the preview makes its own, in `.finish` quality, and calls `update(LiveLookConditions(focalLength35:))`, or the vignette is that of 24 mm.
- `LookRendering`: `prepareLive` may take a while and never runs on the main thread. `encodeLive` throws `LookBusy` while a prepare runs, and the caller keeps the last picture. Output textures need `.renderTarget` and `.shaderWrite`.
- `CubeRenderer` holds one prepared look for live frames, so make a second one for work beside the preview.

### Exports (WP-41, 60, 62, 65)

- `FinishModel.add(_:look:preset:framing:holdsStill:straighten:)` adds a job. `hold` says why the queue waits, `reasonAgainst(_:)` why a take can't be exported.
- `FinishWork.make` makes one export, and `FinishRenderer` its frames. A `FinishGate` holds or stops it from any queue. The same job always gets the same grain.
- The queue file keeps the last ten finished exports with their place, and `FinishedExport.note` when something didn't work out.

### Work in the background

Exports and photo developing wait while a take runs, while the phone is hot and while `model.bench.isOpen` is true. Anything new that uses the GPU has to do the same (`BenchRunner.holdOtherWork`).

## Fakes

- `FakeCamera` publishes 24 frames a second of a synthetic Log 2 frame: a ramp from code 0 to 1, a red patch above the clip level, a patch a sixth of a stop under it, middle grey, and a frame counter as black and white squares. `FakePattern` holds the place and exact value of each patch, so tests never use typed-in numbers.
- `FakeCamera.simulate { $0.phase = .needsPermission }` sets any state for a screenshot. `supportsExposure` plays a phone that refuses a mix, `endTake(reason:)` ends a take the way heat or a call do, `loseTake()` leaves it without a result, and `setPhotoStep { }` makes a photo wait or fail.
- `AppEnvironment.takeTools` replaces the free space and the length of a movie in tests.
