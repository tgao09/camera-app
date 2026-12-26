# Risks and sources

No camera code from this project has run on tony’s phone yet. This tab lists what could still be wrong, what the app does in that case, and where each fact comes from.

## Open questions only the phone can answer

| Question | If the answer is bad | Settled by |
| --- | --- | --- |
| Does Pro Video Storage accept an app signed with a free Apple ID? | Record HEVC Log 2 into the app folder, or ProRes to an SSD (WP-52) | Check A, bench 5 |
| Can one session record ProRes and feed the live picture at full rate? | `movieFile` layout, with a simpler preview | Bench 6, 7, 10 |
| Does Pro Video Storage accept open gate RAW from our app? | SSD, or our own Log in HEVC | Bench 9 |
| Do RAW video frames carry their black level, white level and color matrix? | Decode one recorded RAW file per lens and store its values | Bench 9 |
| In which order do packed RAW frames store their bits? | Nothing to do: the app knows both orders and picks one from the picture. A wrong pick looks like colored noise | Bench 9, 12 |
| Do live frames carry their own exposure data while recording Log? | Read the device’s values, which may lag by two frames | Bench 11 |
| Does the clip point move with iris, shutter or white balance? | Add points to the calibration and show *estimated* in between | Check B |
| Can our own full-size Log keep 24 fps for 3 minutes? | The mode stays hidden, and RAW does the job | Bench 12 |
| Is the film engine under 12 ms a frame on this phone? | Baked LUTs live, engine for photos and finished copies | Bench 14 |
| How hot does the phone get in 10 minutes? | The preview steps down first, the file never does | Check B |

**One more, from the review:** does every mode accept iris, shutter and ISO all set by hand? One published app met an iPhone 18 Pro that refused it ([its fix](https://github.com/security-union/remote-shutter/pull/272), as the reviewer read it). If a mode refuses, the app keeps shutter and ISO, gives the iris back to the camera, and says so. Bench 2 settles it.

## Risks while building

| Risk | What to do |
| --- | --- |
| iOS code can’t be type-checked on Linux, so the first Mac builds show many errors at once | Build at the end of a wave, fix the whole list, then build again |
| Mac minutes run out | The tally in `docs/mac-minutes.md`. Stop at 170 minutes and tell the coordinator, because more costs money and that is tony’s decision |
| The film engine doesn’t build for iOS, or 4:2:2 color comes out wrong | The RGBA input path, then the baked LUTs. WP-30 has the limits |
| `spectral_film_lut`, the generator for baked LUTs, changes or fails to install | The version is pinned. Without it, ship *Neutral 709* and let tony import LUTs |
| Sideloadly or free signing changes | TestFlight with the $99 account. The code doesn’t change |
| An iOS update changes behavior | Layouts and calibration remember the iOS build and get tested again after an update |
| A take is lost | Fragments every few seconds, a sidecar from the first frame, recovery at launch, and no automatic deletion |

## Choices made for tony

Easy to change later. Each one is a constant, a setting or a name.

| Choice | Why | Where to change it |
| --- | --- | --- |
| Free Apple ID and Sideloadly first | Costs nothing. The app has to be refreshed every 7 days | **Build and install from Windows** |
| 48 MP ProRAW is the default photo | The plan recommends it. 12 MP RAW is one tap away | Settings |
| The clean take is always kept, and the look goes into a finished copy | The look can change later. It needs more space | Settings, WP-51 |
| Working name ProCam, `app.procam.camera` | It needs some name. Changing the bundle ID later makes it a new app on the phone, so do that before real use | `project.yml` |
| Eight first looks, *Day 250* for video and *Portrait 400* for photos | A spread of negative, slide and black and white. Tony’s check C picks favourites | `looks.json` |
| Finished copies use Rec.709 with gamma 2.2 | A middle way between the phone and a Windows laptop | One constant in WP-41 |
| Recording stops with 1 GB or 8 seconds of fast space left | A safe end is worth more than the last seconds | One constant in WP-02’s RecordGate |

## Where this spec corrects the plan

- **RAW video has a live picture.** The plan says Apple has no ready-made preview for ProRes RAW. The iOS 27.3 headers have a separate preview-sized output for it, and `rawDual` uses that.
- **The film model isn’t written from scratch.** The plan sketches our own film math. An Apache-2.0 engine already does that chain on the iPhone’s GPU, so the app wraps it.
- **Developing our own Log runs on Bayer frames,** which the headers offer as a 12-bit format next to the RAW recording. Whether iOS delivers both at once is bench check 12.

## What was checked, and how

| Item | Check | Result |
| --- | --- | --- |
| `CamCore` types and math | Compiled and tested with Swift 6.4.4 on Linux | 18 tests pass |
| `Protocols.swift` | Type-checked on Linux against small stand-ins for Apple’s modules | Passes |
| Camera API names | Looked up in the iOS 27.3 headers | Found |
| `check-linux.sh`, `install-swift-linux.sh` | Run | Pass |
| Runner, Xcode 27.2, Metal compiler, unsigned install file | A small test app built twice on GitHub on Dec 26 | Works, about 25 seconds a run |
| `app.yml`, `film-engine.yml` and the Mac scripts | Syntax only | **Not run** |
| Swift snippets that use Apple’s frameworks, and all shaders | Read against headers and working apps | **Not compiled** |
| Film engine | Read its source and build files | **Not built** |
| Installing from Windows | Read Sideloadly’s documentation | **Not tried** |

## Sources

Read on December 25 and 26, 2026. The [build plan](https://claude.ai/artifact/WZPsBeL53xy55ZNa7mmRQJ) has its own longer list, and this spec relies on it for what other camera apps do.

**Apple**

- iOS 27.3 camera headers, read in a public copy: AVFoundation, CoreMedia, CoreVideo, VideoToolbox, CoreImage
- [WWDC26: Pro Video Storage](https://developer.apple.com/videos/play/wwdc2026/303/) and [24 and 48 MP photos](https://developer.apple.com/videos/play/wwdc2026/304/)
- [TN3104, recording ProRes](https://developer.apple.com/documentation/technotes/tn3104-recording-video-in-apple-prores)
- [Apple Log 2 and photo capture](https://developer.apple.com/documentation/avfoundation/avcapturecolorspace/applelog2)
- Developer forum threads [807734](https://developer.apple.com/forums/thread/807734), [814335](https://developer.apple.com/forums/thread/814335), [835263](https://developer.apple.com/forums/thread/835263) and [839021](https://developer.apple.com/forums/thread/839021)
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
