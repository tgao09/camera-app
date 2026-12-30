# Tests and report file

Four layers of testing, cheapest first. Only the last one needs the phone. What it said so far is in [`docs/status.md`](../status.md).

| Layer | Where | Covers |
| --- | --- | --- |
| `CamCore` tests | Linux, seconds, free in Claude’s container | All maths and logic |
| Syntax and rules check | Linux | Every Swift file parses, no banned calls |
| `AppTests` | iPhone Simulator on a cloud Mac | Shaders on synthetic frames, writers, state, the bench on fakes, screenshots |
| Phone test | The iPhone, *Phone test* in Settings | Everything about the real camera |

## AppTests

- Test shaders by rendering offscreen and reading pixels back. Compare with the `CamCore` function that defines the result, never with a saved picture.
- Give every asynchronous test a 10-second limit.
- **Screenshots:** one test launches each main screen sideways, and the main ones upright, with the fake camera and adds a PNG of each to the test result as an attachment. `scripts/publish-screenshots.sh` puts them on the `ci/screenshots` branch, where Claude can fetch them. A window snapshot leaves out Metal layers, so in tests `CameraView` draws the last frame offscreen and shows it as an image. Look at them before calling a screen done.
- The Simulator has no camera, no Pro Video Storage and no ProRes encoder. Tests that need those are skipped with a reason, not faked.

## The phone test

The code calls it the bench. About 20 minutes. IDs are fixed, because code and docs refer to them.

| ID | Check | What it records | Settles |
| --- | --- | --- | --- |
| 1 | Formats | From `diagnostics()`: the video and photo modes of every rear camera. All formats with their properties are in `formats` of the report | Which modes exist |
| 2 | Controls | Sets three values each for iris, shutter, ISO, focus and white balance, reads them back, times the change. For the format of every mode, asks `supportsExposureModeCustom` about every auto and manual mix, all three by hand included, once with plain numbers and once with the `.current…` constants | Which mixes work, how fast |
| 3 | Layouts | Runs each layout for 5 seconds: `hardwareCost` from `diagnostics()`, size of the first frame, frames, drops, codec and pixel format lists, whether frames carry Exif | Default layout |
| 4 | Lenses | Switches 13, 24, 100, 48, 200 and times each. Reads `lensAperture` | Lens rail |
| 5 | Pro Video Storage | Supported, size, left, busy reasons, one refill with its time and, if it failed, iOS’s reason. A failed refill is a note and no failure | Works with this signing |
| 6 | ProRes Log 2 | 20 seconds, 3840 x 2160 at 24, in 422 HQ, the heaviest codec, `singleStream`, live preview on | Main path |
| 7 | ProRes, fallback | The same with `movieFile` | Fallback path |
| 8 | HEVC Log 2 | 20 seconds into the app’s folder, without Pro Video Storage | Recording without reserved space |
| 9 | Open gate | 10 seconds small Log, 10 seconds ProRes RAW with `rawDual`, and with `movieFile` only if that fails. One that records is enough, and `rawWay` names it. Iris moved from f/2.8 to f/4 halfway. Decodes one RAW frame and lists its attachments | RAW path, own-Log inputs, iris during a take |
| 10 | Preview | GPU time and skipped frames over 20 seconds. The person answers: does the color look right, are the stripes on the lamp? | Preview |
| 11 | Clip point | The calibration on the 24 mm lens. Offers the other two | Zebras |
| 12 | Own Log speed | 3 minutes at 24 fps, full size, first to nowhere, then 30 seconds each to HEVC and ProRes | Whether the app offers own Log |
| 13 | Photos | One of each kind per lens, at a fixed 1/60 s and ISO 200, Exif compared. Also ProRAW at 48 and 200 mm, a Bayer photo at 1/15 s, and how bright a card comes out in both kinds of RAW. Without a Bayer photo, the RAW types iOS lists in other setups (`rawTypes…`) | Photo sizes, exposure promise |
| 14 | Film engine | 10 seconds live for 3 looks, one 12MP still, GPU times, a color-bar frame through 4:2:2 chroma | Engine or fallback |
| 15 | Interruption | The person locks the phone during a take, unlocks it, and the app checks the file | No lost takes |

The report also has an entry with ID 0, *Before the test*: battery, Low Power Mode, free space, Pro Video Storage and heat. It is `unsure` when the person went on although something wasn’t ready.

### What counts as a pass

- **Takes (6 to 9):** RAW files carry metadata, 0 failed appends, no more than 1 dropped frame in 20 seconds, frame gaps within 1 ms of 1/24 s (1.7 ms for `movieFile`, because iOS counts those files in 1/600 s), color tags right, file closed within 10 seconds of stop.
- **Preview (10):** at least 23 of 24 frames drawn each second, GPU under 12 ms.
- **Own Log (12):** 95th percentile GPU time under 30 ms, no missed frames after 3 minutes, thermal level below serious.
- **Photos (13):** size as asked at 13, 24 and 100 mm, and for 12MP Bayer both shutter and ISO within 5%.

## The report file

`Documents/Reports/report-<yyyy-MM-dd-HHmm>.json`. Pretty-printed, sorted keys, dates in ISO 8601, no location, no names, no Apple ID.

```json
{
  "schema": 1,
  "app": { "version": "0.1.0", "build": "12", "commit": "abc1234", "filmEngine": "04abfa62", "fakeParts": [] },
  "device": { "model": "iPhone19,2", "ios": "27.3", "iosBuild": "24D45", "freeBytes": 151000000000,
              "battery": 0.82, "lowPower": false, "thermal": "nominal" },
  "proStorage": { "status": "ready", "initialBytes": 40000000000, "remainingBytes": 37000000000 },
  "formats": [ { "lens": "wide24", "width": 3840, "height": 2160, "pixelFormat": "x422", "minFPS": 1, "maxFPS": 120,
                 "colorSpaces": ["appleLog2"], "isoMin": 55, "isoMax": 5280, "apertureMin": 1.48, "apertureMax": 4,
                 "apertureStops": [1.48, 1.8, 2.8, 4], "shutterMin": 0.00002, "shutterMax": 0.04, "binned": false,
                 "photoSizes": ["4032x3024"], "zoomBeforeUpscale": 2, "stabilization": ["off"] } ],
  "checks": [ { "id": 6, "name": "ProRes Log 2", "status": "passed", "seconds": 31.2,
                "values": { "hardwareCost": 0.61, "gpuMedianMs": 6.1, "stopToClosedSeconds": 1.4 },
                "errors": [], "answer": null } ],
  "takes": [ { "check": 6, "layout": "singleStream", "wantedSeconds": 20, "stopToClosedSeconds": 1.4, "problems": [],
               "result": { "...": "a TakeResult" }, "readBack": { "codec": "apch", "width": 3840, "height": 2160,
               "frames": 480, "gapMinMs": 41.6, "gapAverageMs": 41.67, "gapMaxMs": 41.7, "gapWorstErrorMs": 0.07, "missingAtSeconds": [],
               "logTransfer": "AppleLog2", "matrix": "ITU_R_2020", "audio": "lpcm 48000 24", "bytesPerSecond": 88300000,
               "metadata": ["mdta/com.apple.quicktime.make"] } } ],
  "calibration": [ { "...": "a LensCalibration, plus iosBuild, points, variants and rawCheck" } ],
  "log": [ "the last 300 warnings and errors, one JSON line each" ]
}
```

Three more sections help with bugs outside the bench: `drive` is what iOS says about a connected drive, without its name, `camera` is the `CameraDiagnostics` of the running layout without its formats, and `settings` is the `AppSettings`. `camera` is missing and `formats` is empty when the camera doesn’t answer within 5 seconds. Fields without a value are left out. A number that JSON can’t hold becomes `"nan"`, `"inf"` or `"-inf"`. A second report in the same minute gets `-2` at the end of its name.

The numbers above are made up to show the shape. `status` is `passed`, `failed`, `skipped` or `unsure`. `values` is a flat object of numbers and strings, so a new measurement never breaks the reader. Yes and no are the words `yes` and `no`.

`readBackError` takes the place of `readBack` when the file couldn’t be read. `gapWorstErrorMs` is the largest distance of a gap from a whole number of frames, so a dropped frame counts as a drop and not as a wrong gap as well. `missingAtSeconds` says where frames are missing: right at the start means a slow start, anywhere else a phone that can’t keep up.

A part of a check that couldn’t run, such as ProRes without Pro Video Storage, leaves a value `<part>.skipped` with the reason. That is no failure. Check 14 gives no `isGoodForLive` when the phone was still hot and the engine was too slow.

`scripts/read_report.py` runs on Linux, prints the verdict for every check against the pass rules above, and lists what each failure changes. The rules are there and in `BenchRules` in `CamCore`, so change both.
