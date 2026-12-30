# Capture, recording and the phone test

The part between the lens and the file, and the test that proves it on the phone. **iOS camera rules** has what iOS demands. This tab has what the app does.

## Files and failures (WP-02, 03)

**Names** (`CamCore/Files/TakeName.swift`). A take is `A001_1530_24mm_LOG2.mov`: roll letter, three-digit number, local time, focal length, kind. Kinds are `LOG2`, `OG` (small open gate), `RAW`, `OWNLOG` and `BAKED`. A graded or Log export has the same stem and `_LOOK-<look>`. A photo is `P0001_1530_24mm.dng`, or `.heic`, and its finished picture `P0001_1530_24mm_LOOK-portrait400-print83.heic`. The next number is one more than the highest in that day's folder. After A999 comes B001, after Z999 comes Z1000. Special characters in a look's ID become dashes, and a name that is taken gets `-2`.

**Sidecars** are JSON files beside each take and photo. A take's sidecar is written at the start and finished at the end, so a crash still leaves a record. It holds the plan, the result, app build, phone model, iOS version, calibration, white balance, and every change of exposure during the take.

| Folder | Content |
| --- | --- |
| `Documents/Takes/2026-12-26/` | Takes, sidecars, exports. Left out of device backups |
| `Documents/Photos/2026-12-26/` | Photos, sidecars, finished pictures |
| `Documents/LUTs/` | `.cube` files dropped in from a computer |
| `Documents/Reports/` | Logs and reports |
| `Application Support/` | Settings, calibrations, the export queue, results of the phone test, imported LUTs, saved looks |

- `Log` writes JSON lines to `log-<date>.txt`, errors at once and the rest every 2 seconds. It keeps 14 days and at most 20 MB.
- An unreadable settings file is renamed to `settings-broken.json` and replaced with defaults.
- `running.json` exists while the app runs in front. If it is there at launch, the last run crashed, and the app offers the report. Going to the background counts as a clean stop, because iOS ends apps there without a word.

**Recording gate** (`RecordGate`): ready with the seconds left, blocked with a reason and fixes, or stop now.

| Where | Refuses to start under | Stops at |
| --- | --- | --- |
| Pro Video Storage | 2 GB or 20 seconds, whichever is more | 1 GB or 8 seconds |
| The app's folder or a drive | 4 GB or 20 seconds, whichever is more | 2 GB or 8 seconds |

If the reserved space can't be read during a take, the app keeps recording and counts down from the last known value.

**Exposure logic** (`CamCore/Controls`): leaving auto starts from the current reading, so the picture doesn't jump. The shutter angle stays the same when the frame rate changes. `resolveExposure` decides what happens when iOS refuses a mix.

## Capture engine (WP-10)

`CaptureEngine` is the only code that touches the session and the devices. It runs on its own queue as an actor.

- `FormatCatalog` reads what each lens offers, `FormatChoice` in `CamCore` picks the format. The app offers 24, 25, 30, 23.976 and 29.97 fps, and these recordings:

  | On screen | Size | Codecs |
  | --- | --- | --- |
  | 4K Log 2, 16:9 | 3840 x 2160 | 422 LT, 422 HQ, HEVC 10-bit |
  | Small Log 2, 4:3 | 1920 x 1440 | 422 LT, 422 HQ |
  | ProRes RAW, 4:3 | 4224 x 3024 | ProRes RAW |
  | Full sensor Log 2, 4:3 | 4224 x 3024 | HEVC, 422 HQ. Hidden until the phone test allows it |

  To a drive, the first three also come at 60, 100 and 120 fps, as far as the lens has them, in 422 LT and RAW.
- `LayoutChoice` orders the ways to record. Log 2: `singleStream`, then `movieFile`. RAW: `rawDual`, then `movieFile`. Own Log: only `rawDual`. A take with a recorded look works only in `singleStream`.
- A layout gets two tries, and with stabilization on a third without it. Failures are remembered by mode and `DeviceInfo.layoutKey`. When a mode has two layouts and both failed, it starts over with the first, because the cause may be gone. Heat, calls, storage and drives never count against a layout.
- If a recorder fails within the first 2 seconds, the layout is marked as failed, the next one is applied, and the error is shown. The take isn't restarted by itself.
- 24 to 48 mm and 100 to 200 mm only change the zoom, also during a take. Another lens sets the session up again and is refused during a take. Open gate and RAW have no 48 and 200 mm.
- Pixels never rotate. How the phone was held is written as the track transform, frozen at the start of a take. An upright 4K take is 3840 x 2160 in the file and is shown as 2160 x 3840.
- `FrameTap` reads each frame's exposure from its Exif attachment and its color from its tags.

## Recorders (WP-11)

- `SampleRecorder` (`AVAssetWriter`) is the main one, `MovieFileRecorder` the fallback. Timecode and length come from recorded frames, not from a clock.
- The first frame's size is compared with the mode. If they differ, the take ends with `error: wrong frame size`, because a scaled-down take must never look like a good one.
- ProRes 422 without Pro Video Storage is refused inside the phone with a clear error. Only ProRes RAW may go to ordinary space, see *Pro Video Storage* in **iOS camera rules**.
- Each finished take's data rate is saved by mode and makes the *min left* text exact.
- Files count time in 1/24000 s. With 1/600, which iOS suggests, frames are up to 1.7 ms off.

## Preview (WP-12)

- `PreviewRenderer` keeps only the newest frame, has at most 2 in flight, and never makes the recorder wait.
- The order is: luma and chroma to Log codes, decode, look or normal view, then zebras or false color. Zebras always come from the clean Log codes, never from the picture with the look.
- Look textures are as large as the picture on the screen, never larger than the frame. From thermal level serious on, they have half that size and every second frame is drawn.
- The picture is fitted with black bars. It is turned as `ScreenTurn` says: by 90 degrees when the phone is upright, by 180 with the home side left. Looks are drawn before that, as the sensor sees the picture. `CameraView(model:onPictureRect:)` reports the picture's rectangle, which taps and guides need.
- While a look is being prepared, the last picture stays for up to 500 ms, then the normal view shows. If a look fails, the normal view and one banner show.
- `PreviewColour.h` holds the frame decode for all shaders, and `FrameDecode(colour)` fills its uniforms. New shaders include it instead of typing the numbers again.
- `.photoPreview` frames get red stripes from 253 of 255 and no amber. `.rawPreviewYCbCr` frames are turned into Log 2 codes first.
- A window snapshot leaves out Metal layers, so while tests run, `CameraView` lays an image of the newest frame over its layer.

The parts of `Preview.metal` that must match `CamCore`:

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

## Bayer develop on the GPU (WP-14)

*Our own Log from sensor data* in **Colour and clipping** has the maths.

- One compute kernel works on blocks of 8 x 2 pixels, in `float`. With the demosaic in `half`, a noise picture came out two codes off.
- Metal has no texture format for `btp2`, so the frame's memory is wrapped as a buffer. If Metal refuses, it is copied, and the log says so.
- Output is `x422` for ProRes and `x420` for HEVC. Quarter size averages each 2 x 2 group without a demosaic.
- `BayerBenchmark` measures GPU time, missed frames, heat and battery for bench check 12.

## Photo capture (WP-15)

- `PhotoProcessor` is the delegate, one per shot, and answers exactly once.
- 12 MP RAW has a setup of its own for the photo output. The other two modes share one, so switching between them needs no new setup.
- Exif shutter and ISO are compared with the request. More than 5% off sets `wasExposureChanged`, and the screen says so.
- `PhotoFiles` reserves the name when the shutter is pressed and writes the photo exactly as iOS delivered it, whole or not at all. The size comes from the DNG itself (`TIFFPhotoSize`), because the primary picture of a DNG may be its preview.

## The phone test (WP-13)

*Phone test* in Settings. The camera offers it with a card until it has run on this iOS build. **Tests and report file** lists the 15 checks and the pass rules.

- `model.bench` (`BenchRunner`) is the state. `BenchScreen` takes the place of the controls, so the live picture stays visible. While `isOpen` is true, the volume buttons and Camera Control are off, and exports and photo developing wait.
- A check is a type that conforms to `BenchCheck` and is listed in `BenchChecks.all`. `measure(_:)` notes values and problems in its `BenchContext`. A failing check never stops the rest.
- Every camera call of a check goes through `bench.camera { … }`. *Skip* cancels the check's task, and a camera call in a cancelled task would leave the camera failed.
- Every take is read back, then deleted, unless *Keep two of the test clips* is on, which keeps the first Log and the first RAW take.
- Results are saved after every step. A check during which the app closed counts as failed, and the test goes on with the next one. Results of another iOS build are dropped. Leaving the app during any check but 15 makes its result `unsure`.
- After an update of the app, *Only the … that didn't pass* runs just those again and keeps the other results.
- At the end, `LayoutVerdict.list` decides about the layouts: one that worked is remembered as proven, one that failed is switched off only if another one works for the same mode, and one with small flaws stays. `OwnLogOffer` decides about own Log, and check 14 about the film engine in the preview.
- `BenchFile` remembers the running take's files and the switches that check 10 changes. After a crash the next launch cleans up.
- Tests set `model.bench.tools`: `pace` shortens every measuring time, `calibrate` replaces the lamp.
