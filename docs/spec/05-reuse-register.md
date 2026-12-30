# Reuse register

Five open source projects cover most of the hard parts, with licenses that let a private or public app copy from them. Each license was read in the repository itself. The app also carries a projector spectrum from `colour-science` (BSD-3-Clause) and FlatBuffers (Apache-2.0), both inside the film engine. `App/Resources/licences.json` has every notice, and the app shows them under Settings, *Credits*. Read any file at its pin through `https://raw.githubusercontent.com/<owner>/<repo>/<commit>/<path>`.

## Copy or adapt from these

| Project and pin | License | Take | Used by |
| --- | --- | --- | --- |
| `DhaliwalX/fotufilm-engine` @ `04abfa62b40d0bca7f6b5e5d2aebd2305e0110e2` | Apache-2.0, film profiles CC BY-SA 4.0 | The whole Vogel engine, prebuilt | WP-30, 32, 40, 41 |
| `amiriteorg/jackdaw` @ `387ec22836f6ee86a9f0c4f44d1e6119a0c15884` | MIT, © 2026 amirite | `App/Support/ObjCCatch.h` and `.m` as they are. Read `App/Capture/CameraController.swift` for the Pro Video Storage checks, format picking and the order of session calls. Adapt the tick dial in `ManualControls.swift` | WP-03, 10, 11, 20 |
| `antirez/yourecapp` @ `addcdecefb18a3e7a57983eac0dfc3ec1d9d8a21` | MIT, © 2026 Salvatore Sanfilippo. The name YouRec is reserved | `YouRec/CaptureSegmentWriter.swift` and `CaptureAudio.swift` for writer start, audio draining and safe stop. `ColorGrading.swift` for the `.cube` parser and the view shoulder. Read `docs/log-and-luts.md` | WP-02, 11, 12, 22 |
| `aar072/lucent` @ `0a3718f6cb8e8cb90982bea936eff57140cba682` | MIT, © Lucent contributors | `App/Camera/CameraService.swift` for the iOS 27 iris, shutter and ISO priority checks and the photo delegate. `App/Imaging/ImagePipeline.swift` for RAW develop | WP-10, 15, 32 |
| `Eabusham2/HorizonCamera` @ `ce39bdee44b21397c35e85f545d13683c083e519` | MIT, © 2026 Eabusham2 | `Scripts/build_unsigned.sh` and `Scripts/test_simulator.sh` | WP-00 |

## Use as tools, not in the app

| Tool | License | For |
| --- | --- | --- |
| XcodeGen 2.49.1 | MIT | Makes the Xcode project from `project.yml` |
| xcbeautify, on GitHub’s image | MIT | Readable build logs |
| Slang 2026.24.2 | Apache-2.0 with LLVM exception | Compiles the film engine’s shaders |
| OpenColorIO 2.6.0 | BSD-3-Clause | Source of the Apple Log constants, nothing copied |

## Read, never copy

| Project | Why not |
| --- | --- |
| Nitrate, P-Cam, MaxCam, greyVISION, GradeLab, ManualCameraApp | No license, so all rights are reserved |
| OwLens, ViewFinder | Their terms don’t allow reuse |
| spektrafilm, PocketFilm-iOS, Silverphase | GPL-3.0 would force the whole app under the GPL |
| BlitzRecorder, SideStore | AGPL-3.0, same problem |

Whoever has opened a file from this second list must not write the matching part of the app from it. Facts such as “this format list has no 4:3 Log” are fine to use.

## Not worth adding

- **MetalPetal, GPUImage:** the preview needs four small shaders, and a framework would hide the timing we have to measure.
- **VisionCamera:** MIT and well built, but it is a React Native library. Its `VideoFrameOutput.swift` is a good second example of `recommendedMovieMetadata` for ProRes RAW.
- **A LUT package:** the parser is about 100 lines.
- **swift-snapshot-testing:** useful, but each run costs Mac minutes. The Simulator screenshots in **Tests and report file** do the job.

## Written by us because nobody offers it

Clip calibration and per-channel zebras, the Bayer to Log 2 develop on the GPU, the self-choosing capture layout, the phone test bench, and the take flow around Pro Video Storage.

## How to credit

`App/Resources/licences.json` is a list of `{ "name", "url", "licence", "copyright", "text" }`. The credits screen shows it. The film profiles need this line word for word: “Film profiles © MUAStudio Inc., from Fotufilm (https://fotufilm.com), CC BY-SA 4.0.” Add “changed” and what changed if we ever edit one.
