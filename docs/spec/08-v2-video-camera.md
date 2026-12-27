# v2: video camera

Version 2 is the camera tony shoots with: every manual control, live LUTs, honest zebras, open gate, and files that land safely in the app’s own folder.

## WP-20 Dial and manual controls

**Goal:** five values under one dial, usable with a thumb while looking at the scene.

**Needs** WP-02. **Owns** `App/UI/Dial/`.

1. `ValuePill`: iris, shutter, ISO, focus, white balance in one row, like `f/2.8  180°  ISO 100  MF 0.42  5600K`. A value on auto shows its live reading in white with a small `A` before it. A manual value is yellow. The one that owns the dial has a filled capsule.
2. Tap a value to give it the dial. Tap it again to hide the dial. Double-tap toggles between auto and manual through `ExposureLogic.toggleAuto`.
3. `TickDial`: a horizontal scale that moves under a fixed centre mark. It shows the entries of `DialScale`, major ticks taller with labels. Dragging moves one entry per 9 points, with a light haptic tick on each entry and a firmer one on major ticks. A flick keeps moving and slows down. A two-finger drag moves at a quarter of the speed.
4. Send at most 30 requests a second to `CameraModel`, plus always the final value.
5. A control that can’t move is dimmed and explains itself on tap: “The 13 mm lens has a fixed iris, f/2.2.”
6. When the snapshot’s `exposureChange` appears, the camera couldn’t take the request as it was. The values it made manual or gave back to auto flash once, and a one-line note says which: “This mode can’t lock all three. The iris is on auto.” If nothing was accepted, the dial returns to the old value.
7. Shutter labels switch between angle and time with a long press. The angle is the default in Video, time in Photo.
8. White balance offers four quick stops above the dial: 3200, 4300, 5600, 6500, and *Lock* to hold the current auto value. Tint sits behind a second tap, from -50 to 50.
9. Every control has an accessibility label, value and adjustable action.
10. The tick drawing in Jackdaw’s `ManualControls.swift` may be adapted, with credit.

As built:

- A tap acts at once and doesn’t wait for a second one. The second tap within 0.3 seconds turns the pair into a double-tap. A value that a double-tap made manual keeps the dial.
- On auto, focus reads `A F 0.42`, by hand `MF 0.42`.
- The dial shows the dialled value until the camera confirms it, for at most a second. After a refusal it goes back and the rest of that drag is ignored. A second refusal in a row looks the same in the snapshot, so that one takes 0.3 seconds.
- `resolveExposure` never gives a value back to auto when the mode takes no mix of auto and manual. The dial then sets all three to auto and says so.
- The line above the dial also explains controls that can’t move. It takes the place of the white balance stops for 4 seconds, because the whole panel is 140 points high.
- Once two fingers were on the dial, it stays slow until both have left.
- A white balance stop sets tint to 0 when coming from auto or *Lock*, and keeps a tint set by hand. *Lock* only works from auto, and a second tap goes back to auto.
- Movement, the request limit, the label choice and the wording of the note are in `CamCore/Controls` (`DialMotion.swift`, `ExposureNote.swift`), with Linux tests. Labels of major ticks that would overlap are left out. The tick drawing is our own.

**Done when:** `AppTests` cover tap, double-tap, drag to value, limits, and the 30-a-second cap on the fake camera. Screenshots show all five values in auto and in manual.

## WP-21 Main screen

**Goal:** the picture fills the screen and only what you need stays on it.

**Needs** WP-01. **Owns** `App/UI/Main/`. The screen draws every place through `MainSlots`, which WP-01 wrote. A slot is empty until its package fills it, and the layout must look right with empty slots. Fill the slots of packages that are already merged, as *Plugging in* in the Overview says.

Landscape only. The picture is centred and as large as fits. Controls sit in the black side bars when there are any, otherwise over the picture on 35% black capsules. Nothing goes under the Dynamic Island or into the bottom 21 points.

| Place | Content | Slot or owner |
| --- | --- | --- |
| Left edge, vertical | 13, 24, 48, 100, 200. The active one is circled | WP-21 |
| Top left | Timecode `00:00:12:08`, red while recording. Under it `4K 24 Log 2` and `6 min left` | WP-21, data from WP-25 |
| Top centre | One banner for errors and warnings, which leaves after 6 seconds unless it needs a tap | WP-21 |
| Right edge, middle | Record button, 72 points: a red disc that turns into a rounded square. In Photo it is a white shutter ring | WP-21 |
| Right edge, above it | Video and Photo switch | WP-21 |
| Right edge, below it | LUT button, called *Looks* in Photo, showing the active name | WP-22, WP-42 |
| Bottom centre | Value pill, with the dial above it while a value owns it | WP-20 |
| Over the picture | Focus box, framing guides, grid | WP-21, WP-24, WP-43 |
| Drawer from the right edge | Zebras, false color, histogram, grid, guides, modes, calibration, library, settings, bench | each owner adds one row |

1. **Focus:** tap the picture to focus there. A yellow box appears, and a brightness slider beside it changes `biasEV` while anything is on auto. Long-press locks focus. Convert view points to camera points through the picture rectangle from WP-12. WP-12 also supplies it for the basic preview.
2. **Record button:** a tap starts or stops. It is disabled with a reason while the take gate says blocked. A haptic marks both. While a take is finishing it shows a spinner and can’t be tapped.
3. Volume buttons do the same, through `onCameraCaptureEvent`.
4. A swipe left from the right edge, or a tap on a small handle, opens the drawer. The picture stays visible.
5. Mode text, lens rail, mode switch and drawer rows for modes are locked during a take, apart from 24 to 48 and 100 to 200.
6. Numbers use monospaced digits so nothing jitters. Text is at least 13 points. Touch targets are at least 44 points.
7. States to draw: no camera permission (with a button to Settings), starting, interrupted, too hot, and unsupported phone.
8. Settings screen: default mode and frame rate (24, 25, 30, 23.976, 29.97), default photo mode, finished copy on or off, sound on or off, credits, bench, send report.

As built:

- The places are rectangles in `CamCore/Layout/MainLayout.swift`, and a Linux test proves that nothing overlaps. On an 18 Pro the side bars of a 16:9 picture are taken by the Dynamic Island, so there the controls sit on capsules over the picture. Beside a 4:3 picture they fit into the bars.
- The looks strip and the look editor open in place of the dial, so the picture stays visible. Modes, library and settings are sheets.
- Hold to lock: focus there once, then keep the lens position by hand. While the looks are open and one is active, a hold shows the picture without it instead (WP-42). The dial, another lens or another mode clears the box.
- The brightness slider runs from -3 to 3 stops in tenths. A double tap sets it to 0.
- *Unsupported phone* is a failed camera that has no `capabilities` at all. Otherwise the card says *The camera stopped* and offers *Try again*. Too hot means thermal level critical or shutdown. Serious only shows a label.
- The defaults in Settings apply when the app opens, which is WP-10’s part. The switch back from Photo returns to the last video mode.
- Under a sheet, the volume buttons only stop a running take.

9) **Basic preview:** while the snapshot’s layout is `movieFile`, show a small *Basic preview* label. Dim the look, zebra, false color and histogram buttons, and explain on tap that this recording path has no live frames.

**Done when:** Simulator screenshots of idle, recording, dial open, drawer open, no permission and too hot look right and nothing overlaps on a phone in either landscape direction.

## WP-22 LUTs, live

**Goal:** see the picture through a LUT while the file stays clean Log.

**Needs** WP-02, WP-12. **Read** Colour and clipping. **Owns** `App/Render/Cube*`, `Shaders/Cube*`, `App/Store/LUT*`, `LooksModel.swift`, `App/UI/Looks/`.

1. `LUTLibrary` takes `.cube` files from three places: the system file picker, *Open in ProCam* from Files, and anything found in `Documents/LUTs/` at launch and on return to the app. The `.cube` file type is already in `project.yml`. Parse with `CubeFile`, copy to Application Support, name by SHA-256, keep the original name for display. Show a clear message for a bad file.
2. On import, ask what the LUT expects, with a guess from its title and name: *Apple Log 2* (default), *Apple Log*, or *Rec.709*. It can be changed later.
3. `CubeRenderer` implements `LookRendering`. Frames that aren’t Log 2 first go through `FrameColour`, as **Colour and clipping** says, and then into the input the LUT expects. For Log 2 frames:
   - Log 2 input: feed the R’G’B’ codes straight in.
   - Apple Log input: decode, AWG to Rec.2020, encode, then feed in.
   - Rec.709 input: linear, AWG to Rec.709, the normal view’s shoulder, power 1/2.4, then feed in.
   - Output is read as Rec.709 with gamma 2.4: raise to 2.4, then Rec.709 to P3. `strength` mixes with the normal view in linear light.
4. Store the table in a 3D `.rgba16Float` texture and interpolate tetrahedrally in the shader, matching `CubeFile.sample` within 1/1023.
5. The looks from `looks.json` go through `FilmEngine.usable(_:)` first. The looks sheet: a horizontal strip of names, *None* first, tap to apply at once. Swipe up on a LUT to rename, change its input, or delete it.
6. The active look is saved per mode, video and photo. The take’s sidecar names it.
7. Ship one LUT of our own, *Neutral 709*, in App/Resources/LUTs/. A small Swift script writes it from the normal view with the CamCore functions. A cube look whose file starts with bundle: is read from the app bundle instead of Application Support, by its file name alone because XcodeGen copies resources flat, and baked film looks use the same rule. Add its entry to looks.json, or create that file if WP-30 hasn’t yet. The feature can then be tested without any import.

As built:

- `CubeLook.apply` in `CamCore/Looks/CubeLook.swift` is the reference for the whole step from frame to screen, and `CubeInput.guess` reads the title and the file name. For a Rec.709 LUT, only the shoulder of the normal view is used and not its clamp to P3, because that clamp would shift colors that lie outside P3.
- `CubeRenderer` is a compute shader, so `output` needs the usage `.shaderWrite`. It holds one prepared look for live frames. Whoever renders beside the preview makes a second one with `CubeRenderer(files: LUTFiles(folders: environment.folders))`.
- `LUTLibrary` copies a file before the question about its input, and removes the copy if the answer is *Don't import*. `library.json` beside the copies is the list. Files in `Documents/LUTs/` are never changed or deleted, and each one is offered once, or again after its size or date changed.
- A picked or opened LUT is applied at once. One found in `Documents/LUTs/` only joins the strip. The question waits while a take runs or a sheet is open.
- The strip changes an imported LUT in its own place, so a new input shows on the live picture. Looks that ship with the app can't be changed.
- `scripts/make-neutral-lut.sh` writes *Neutral 709*. With 33 points it is up to 1% of the light away from the normal view, around the start of the shoulder. A Linux test compares the shipped file with the maths.

**Done when:** Linux tests cover the parser, and `AppTests` compare the shader with `CubeFile.sample` on 1,000 colors. *Phone:* the recorded file stays Log with a LUT on.

## WP-23 Zebras and calibration

**Goal:** stripes that appear exactly where the sensor clips, on each lens.

**Needs** WP-10, WP-12. **Read** Colour and clipping, from *Where the picture clips* on. **Owns** `App/Diagnostics/Calibrat*`, `App/Store/CalibrationStore.swift`, `App/UI/Calibration/`.

1. `Calibrator` is a `FrameConsumer` that runs steps 1 to 9 of *Calibration* as a state machine, with progress and cancel. It restores the previous mode and exposure afterwards.
2. The histogram runs on the media queue on every fourth pixel of the central quarter, and must stay under 2 ms. Move it to a compute shader if it doesn’t.
3. The screen shows the live picture, how much of the target area is clipped, and one instruction at a time: “Point the camera at a bright lamp. Get closer.” It turns green when the plateau is found.
4. Results: a small chart per lens with measured points and the fitted curve, the two numbers, the RMS error, and any note from step 8. *Use it*, *Again*, *Reset to default*.
5. `CalibrationStore` saves `calibration.json` with a version, all measured points and the iOS build. Warn when the iOS build changed since.
6. Feed `PreviewSettings.calibration` for the active lens. The drawer row toggles zebras and shows *default*, *measured* or *estimated*.

**Done when:** `AppTests` run the calibrator against a fake camera that clips by a known `ClipModel` with noise, and recover H0 within 0.05 stops and the knee within 10%. *Phone:* check 11, then compare with a take: pull the highlights down in Resolve, and the striped area must be flat.

## WP-24 Open gate and framing guides

**Goal:** record the whole sensor and still frame for the crop.

**Needs** WP-10, WP-11, WP-21. **Owns** `App/UI/Overlays/`, `App/UI/Modes/`.

1. The mode sheet lists what this lens and phone really offer, from `LensCapabilities`: `4K Log 2`, `Open gate small, Log 2, 1920 x 1440`, `Open gate RAW, 4224 x 3024`, each with frame rates, codec, gigabytes a minute and how long the reserved space lasts.
2. Choosing RAW explains three things once: it needs grading in an editor that reads ProRes RAW, there is no stabilization, and 48 and 200 mm are off. The picker for the opening mode in Settings asks too.
3. Guides: 4:3, 16:9, 2.39:1, 9:16, 1:1, drawn from `FramingGuide.rect` on the picture rectangle. Outside the frame the picture is dimmed by 45%, with a thin white line. Two guides can be on at once.
   The screen uses `FramingGuide.frame(in:)`, which works from the picture as shown and so fits a desqueezed one too. With two guides, only what is outside both is dimmed. They are switched on in the drawer, kept in `AppSettings.framingGuides`, and hidden in photo mode.
4. The chosen guide goes into the sidecar. With two, it is the one that was switched on first, `settings.framingGuides.main`, which WP-25 puts into `TakePlan.framing`. The file always keeps the full picture.
5. Stabilization stays off in every mode. Set `preferredVideoStabilizationMode = .off` on each connection.

**Done when:** screenshots show each guide on 16:9 and 4:3 pictures in the right place. *Phone:* check 9 and a RAW take that opens in an editor.

## WP-25 Take flow, files, storage safety

**Goal:** tony never loses a take and always knows how long they can record.

**Needs** WP-02, WP-10, WP-11. **Read** *Pro Video Storage* in iOS camera rules. **Owns** `App/Store/Take*`, `TakesModel.swift`, `App/UI/Library/`.

1. `TakeCoordinator` is the only code that starts and stops takes: ask `RecordGate`, make the name and folder, build the `TakePlan` with the active look and `settings.framingGuides.main` as its `framing`, call `startRecording(_:to:)` with the full file URL, write the sidecar, refill Pro Video Storage, update the list, tell the finishing queue.
2. The *min left* text updates every second from `StorageEstimate.seconds`, with measured data rates once they exist. Under 2 minutes it turns amber, under 30 seconds red.
3. When the gate blocks, the record button shows why and what to do: *Refill now*, *Open Settings*, or *Record HEVC instead*. HEVC records Log 2 into the app’s folder.
4. Start the sidecar at the start of the take and finish it at the end, so a crash still leaves a record.
5. At launch, look for takes whose sidecar isn’t finished. Try to open the file, keep it if it has at least one second of video, mark it *recovered*, and say so.
6. Refill after each take. The next take may start while the refill runs only if `busyReasons` is empty, so wait up to 5 seconds and then show *Preparing storage*.
7. **Library:** takes by day, newest first, with a frame, length, size, mode and look. Play in full screen through the take’s look. Share, rename, delete with a confirmation. Multi-select for share and delete. Show total size and free space.
8. Exclude `Documents/Takes` from device backups with `isExcludedFromBackup`, because the files are huge. Photos and LUTs stay included.
9. Never delete or overwrite a file on the app’s own decision.

As built:

- `TakesModel` decides when, `TakeCoordinator` starts and stops, and `TakeStore` does everything on the disk. `CamCore/Files` holds how a folder is sorted into takes, the renaming, and the text after a take.
- The space is checked when the camera or the storage changes and once a second. *Preparing storage* appears after 5 seconds of being busy. Before that, a press on record waits.
- Two buttons fit under the reason, so the third fix is left out. *Record HEVC* takes the same shape and frame rate if the lens has it, otherwise the nearest, which is 4K for open gate.
- A take that gets no picture within 8 seconds is stopped.
- If a camera error costs the result of a take, the file is opened and measured, as after a crash.
- After a crash, a take whose movie is shorter than a second or can’t be opened is marked as an error, and its file stays. If there is no file, the app says that too. Each is said once. A file that turns up later, or couldn’t be opened, gets another try at every launch.
- A take that couldn’t start leaves its small details file, because the app deletes nothing by itself. The library doesn’t show it.
- *Rename* adds words after the fixed part: `A003_1530_24mm_LOG2 beach.mov`. The details and the finished copies are found by the number, so they keep their names.
- *Delete* removes the clean take, its details and its finished copies. *Delete, but keep finished copies* frees the large file only.
- The library opens only between takes, and *Play* shows Log takes through a second `PreviewRenderer` with the take’s look. Finished copies and RAW takes play in Apple’s player. The small pictures in the list are Apple’s own frames, without the look, so Log looks flat there.
- *Verify on phone:* that iOS hands out the Log frames of a take unconverted for playback, that RAW takes play at all, and that sound comes from the speaker while the camera runs.

**Done when:** `AppTests` run a take on fakes, simulate storage running low and a crash in the middle, and end with the right files and sidecars. *Phone:* check 15, and a folder that shows up in Apple Devices on Windows.

## WP-26 Camera Control button

**Goal:** the phone’s side button drives the same dial.

**Needs** WP-10, WP-20. **Owns** `App/Capture/CameraControls.swift`.

1. If `session.supportsControls`, add up to `maxControlsCount` controls in this order: an index picker for lens, then one each for iris, shutter, ISO and focus, then looks. Use `AVCaptureIndexPicker` with the labels of `DialScale`, and `AVCaptureSlider` for focus, 0 to 1.
2. Actions arrive on the camera queue through `setActionQueue`, and go through the same `CameraModel` calls as the dial. Changes from the dial set the control’s value back. The button has no entry for auto: on auto it stands where the camera is, turning it makes the value manual, and a double tap on the pill gives it back.
3. Rebuild the controls on lens or mode change inside the same configuration block. Disable what can’t move, with `isEnabled = false`.
4. Set the controls delegate. While the system overlay is showing, hide our own dial. The sign for that is the fullscreen appearance (`sessionControlsWillEnterFullscreenAppearance` and `…WillExit…`), as Apple's header advises. *Active* may only mean that the button can be used.
5. A full press starts or stops a take through `onCameraCaptureEvent`, which WP-21 already handles.

**Done when:** Mac build green. *Phone:* swipe on the button moves the ISO and the pill follows.
