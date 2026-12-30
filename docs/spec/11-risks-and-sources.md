# Risks and sources

What the phone test has settled and what is still open is in [`docs/status.md`](../status.md). This tab lists what could go wrong, what the app does then, and where the facts come from.

## If something turns out badly

| Question | What the app does | Settled by |
| --- | --- | --- |
| iOS never lets the app record ProRes RAW inside the phone | RAW to a drive, or our own full-size Log | Bench 9 |
| RAW video frames lack levels or the color matrix | Values from a decoded RAW file, for the 24 mm lens only. Without gains in the live frames, own Log stays hidden | Bench 9 |
| Our own Log can't keep up on a hot phone | The take ends and is kept | Bench 12, long takes |
| Live frames don't carry their own exposure data | The device's values, which may lag by two frames | Bench 3 |
| The clip point moves with iris, shutter or white balance | The calibration notes it and shows the note | Bench 11 |
| The film engine is too slow, or its colors come out wrong | The baked LUTs in the preview, the engine for photos and exports | Bench 14 |
| A capture layout fails | The next one, after two tries. It is remembered for this iOS build | Bench 3, 6, 7 |

## Standing risks

| Risk | What to do |
| --- | --- |
| iOS code can't be type-checked on Linux, so a Mac build after many changes shows several errors at once | Fix the whole list, then build again |
| Mac minutes run out | The tally in `docs/mac-minutes.md`. More costs money, and that is the owner's decision |
| Sideloadly or free signing changes | A paid developer account and TestFlight. The code doesn't change |
| An iOS update changes behavior | Layouts, own Log and calibrations remember the iOS build. The phone test is offered again after an update |
| A take is lost | Fragments every few seconds, a sidecar from the first frame, recovery at launch, and no automatic deletion |
| Changing the bundle ID `app.procam.camera` | It makes a new app on the phone, and deleting the old one deletes its files. Copy them off first |

## Easy to change

| Choice | Where |
| --- | --- |
| Name of the app | `project.yml` |
| Looks and their starting values | `App/Resources/looks.json` |
| Gamma 2.2 of graded exports, between how Windows and the iPhone show Rec.709 | `FinishColour.gamma` |
| When recording stops for lack of space: 1 GB or 8 seconds in the reserved space | `RecordGate` |
| When the preview's look gets simpler: 14 ms a frame | `LookGovernor` |

## Sources

Read on December 25 and 26, 2026.

**Apple**

- iOS 27.3 camera headers, read in a public copy: AVFoundation, CoreMedia, CoreVideo, VideoToolbox, CoreImage
- [WWDC26: Pro Video Storage](https://developer.apple.com/videos/play/wwdc2026/303/) and [24 and 48 MP photos](https://developer.apple.com/videos/play/wwdc2026/304/)
- [TN3104, recording ProRes](https://developer.apple.com/documentation/technotes/tn3104-recording-video-in-apple-prores)
- [Apple Log 2 and photo capture](https://developer.apple.com/documentation/avfoundation/avcapturecolorspace/applelog2)
- Developer forum threads [807734](https://developer.apple.com/forums/thread/807734), [814335](https://developer.apple.com/forums/thread/814335), [835263](https://developer.apple.com/forums/thread/835263) and [839021](https://developer.apple.com/forums/thread/839021)
- [WWDC26 on the dynamic aspect ratio](https://developer.apple.com/videos/play/wwdc2026/341/), and the UIKit header `UIWindowScene.h` of iOS 27.2 for turning the screen, read on December 30
- [Copying app files to Windows](https://support.apple.com/en-afri/120402)
- [Apple account limits](https://developer.apple.com/support/compare-memberships/)

**Clipping and color**

- [Gamut on ISO and Apple Log 2](https://gamut.io/how-iso-affects-highlight-clipping-in-apple-log-2/)
- [An iPhone 17 measured from the inside](https://github.com/grlessa/iphone-17-camera), in Portuguese
- [OpenColorIO 2.6.0](https://github.com/AcademySoftwareFoundation/OpenColorIO), whose Apple Log and AWG code confirmed our curve and matrices

**Building**

- [GitHub’s Xcode 27 machine](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) and [its prices](https://docs.github.com/en/billing/reference/actions-runner-pricing)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- [Sideloadly’s questions and answers](https://sideloadly.io/faq)

**Code**

Every project we take from or learn from, with its license and commit, is in the **Reuse register**.
