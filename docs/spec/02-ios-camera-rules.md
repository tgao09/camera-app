# iOS camera rules

These rules come from the iOS 27.3 headers, from bugs other camera apps already hit, and from the phone test of December 26, 2026 (build 15). *Verify on phone* marks what no test has shown yet.

## Configure the session

All of this runs inside the `CaptureEngine` actor. The actor’s executor is a `DispatchSerialQueue`, exposed as `nonisolated var unownedExecutor`, so session callbacks can be delivered on the same queue.

1. Permission first: `AVCaptureDevice.requestAccess(for: .video)`, then `.audio`. The app still works without the microphone and records silent takes.
2. Set `session.automaticallyConfiguresCaptureDeviceForWideColor = false` once, or the session overrides the color space.
3. Find physical cameras only: `AVCaptureDevice.default(.builtInUltraWideCamera / .builtInWideAngleCamera / .builtInTelephotoCamera, for: .video, position: .back)`.
4. If exposure is custom, go back to `.continuousAutoExposure` before touching the format. Changing `activeFormat`, `activeColorSpace` or frame durations under a custom exposure has crashed other apps.
5. `beginConfiguration()`. Set `sessionPreset = .inputPriority`, so the session never swaps our format for a preset. Remove old outputs and input. Add the new input and outputs, checking `canAddInput` and `canAddOutput` each time.
6. `lockForConfiguration()`. Set `activeFormat`, then `activeColorSpace`, then `activeVideoMinFrameDuration` and `activeVideoMaxFrameDuration` to the same value. Leave `isAutoVideoFrameRateEnabled` false, because setting durations throws while it is on.
7. Set output pixel formats now. The lists of formats and codecs are only complete once the output is attached.
8. `commitConfiguration()`, then set both frame durations again, because adding an input can reset them. If ProRes is missing from the codec list, run one empty `beginConfiguration` and `commitConfiguration` pair and look again.
9. Check `session.hardwareCost <= 1`. Above that the session refuses to run. Log the value for every layout. Apple only fills it in for several outputs, so 0 is normal for `singleStream` with one output.
10. `startRunning()`, wait up to 3 seconds for the first frame, because some setups are accepted and then never deliver one, then reapply the exposure, focus and white balance requests.

For every output used for recording, set `isDeferredStartEnabled = false` before the commit when `isDeferredStartSupported`. Otherwise the first RAW take can stall.

On every video data output that feeds a recorder, set `automaticallyConfiguresOutputBufferDimensions = false` first and `deliversPreviewSizedOutputBuffers = false` second. The first one is on by default, and then iOS may hand out smaller frames than the format. The recorder checks the size of the first frame as well.

### Choosing a format

Pick by property, never by index:

| Mode | Dimensions | Pixel format of the device format | Color space | Rate |
| --- | --- | --- | --- | --- |
| `log2`, ProRes | 3840 x 2160 | `x422` (10-bit 4:2:2 video range) | `.appleLog2` | supports the wanted rate |
| `log2`, HEVC | 3840 x 2160 | `x420` (10-bit 4:2:0 video range) if one has Log 2, otherwise `x422`. On the tested phone only `x422` does | `.appleLog2` | same. The video output is set to `x420`, which it also offers on an `x422` format |
| `log2OpenGate` | 1920 x 1440 | `x422` | `.appleLog2` | up to 60 |
| `rawOpenGate`, `ownLogOpenGate` | 4224 x 3024 | `btp2` (packed 12-bit Bayer) | leave as the format’s default | up to 60 |
| photo modes | 4:3, with the largest `supportedMaxPhotoDimensions` | `x420` or `420f` | `.P3_D65` | 30 |

When several fit, prefer the one whose highest frame rate is lowest but still enough, then the unbinned one (`isVideoBinned == false`). No format of the iPhone 18 Pro offers Log at full 4:3 size: Apple’s Log 2 open gate ends at 1920 x 1440.

## Exposure, focus, white balance

```swift
// Swift name of the iOS 27 call; Float f-number, CMTime, Float ISO.
device.setExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso) { syncTime in }
```

- **Auto and hold:** pass `AVCaptureDevice.autoLensAperture`, `.autoExposureDuration` or `.autoISO` for a value the system should run, and `.currentLensAperture`, `.currentExposureDuration` or `.currentISO` to leave one where it is.
- **Not every mix is allowed.** `resolveExposure` in `CamCore` decides what to do. It tries the wanted mix, then makes ISO, shutter and iris manual one after the other, and as the last step gives the iris back to the camera. Its `supports` closure asks `device.activeFormat.supportsExposureModeCustom(lensAperture:duration:iso:)` with plain numbers, and if that is refused, once more with the `.current…` constants for values that aren’t changing. Use the form that passed. If nothing passes, change nothing. Tell the person what changed.
- **All three on auto** means `exposureMode = .continuousAutoExposure`, not a custom call with three autos.
- **Ranges:** clamp the shutter to `minExposureDuration` and `maxExposureDuration` by comparing `CMTime` values, not seconds, so rounding can’t push it outside. Clamp ISO to `minISO` and `maxISO`, and the iris to `minLensAperture` and `maxLensAperture`. All five belong to the active format, so read them again after every format change.
- **Fixed iris:** when the lens has a fixed iris, pass its one f-number, `device.lensAperture`, like any other value. `.currentLensAperture` is the second try.
- **Shutter longer than the frame:** the system stretches the frame time to fit, which changes the frame rate. In video, clamp the shutter to the frame time, and set the frame durations again if iOS changed them.
- **Manual shutter with iris or ISO on auto:** iOS cuts it to `activeMaxExposureDuration`. Set that to the wanted time first, and back to `.invalid` when the shutter is on auto or all three are manual.
- **Bias:** `setExposureTargetBias` only does something while at least one value is auto.
- **When it lands:** the completion handler’s time is on the device clock. Convert it with `session.synchronizationClock` before comparing with frame times. With all three values explicit, an iris change is immediate. Otherwise `autoExposureLensApertureRateLimit` smooths it.
- **Focus:** `setFocusModeLocked(lensPosition:)` after checking `isLockingFocusWithCustomLensPositionSupported`. Tap to focus sets `focusPointOfInterest`, then `focusMode = .autoFocus`.
- **White balance:** iOS 26 and later take temperature and tint directly with `setWhiteBalanceModeLocked(whiteBalanceTemperatureAndTintValues:handler:)`. Going through gains instead means clamping each gain to 1...`maxWhiteBalanceGain` first, or it throws.
- **Dial moves:** keep only the newest request. While one call waits for its completion handler, store the next value and send it when the handler fires.

**All three by hand** is accepted on the tested phone, in every mode. ISO alone and iris with ISO are refused on every lens, and shutter with ISO at 24 mm, so the app sets the missing value by hand as well. Other phones may differ: one published app had to work around an iPhone 18 Pro that raised “Unsupported combination of auto/locked parameters (lensAperture locked, duration locked, ISO locked)” ([its fix](https://github.com/security-union/remote-shutter/pull/272)). It may depend on the format: in [Apple’s forum](https://developer.apple.com/forums/thread/848520), another iPhone 18 Pro accepted all three at 4K and 29.97 fps. Don’t set `activeLockedVideoFrameDuration`, because there it limited the shutter to half a frame. So every mix goes through the same question, and bench check 2 asks it for every mode. Never call the older `setExposureModeCustom(duration:iso:)`: on iOS 27 it means “lock the iris where it is”, which is the refused mix.

**Reading values back.** Observe `lensAperture`, `exposureDuration`, `iso`, `lensPosition`, `deviceWhiteBalanceGains`, `exposureTargetOffset` and `isAdjustingFocus` with key-value observation, and publish at most 15 snapshots a second. For zebras, read ISO, shutter and iris from the frame itself: `CMGetAttachment(sampleBuffer, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil)`. Without it, `FrameTap` takes the device’s values and sets `infoIsFromFrame = false`. Bench check 3 says whether frames carry it.

## Record through the sample writer

This is the main recording path. The camera delivers a frame, the media queue appends it, and nothing in between changes the pixels.

```swift
// On the media queue, when the first video frame after "record" arrives.
let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)   // a crash keeps every full fragment
if plan.usesProStorage, writer.isProVideoStorageSupported {
    writer.usesProVideoStorage = true                     // before startWriting, inside ObjC.catching
}
// Query these on the camera actor after startRunning, and hand them over with the plan.
let settings = videoOutput.recommendedVideoSettings(forVideoCodecType: plan.mode.codec.avCodec,
                                                    assetWriterOutputFileType: .mov, outputFileURL: url)
let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings,
                               sourceFormatHint: firstFrame.formatDescription)
video.expectsMediaDataInRealTime = true
// iOS recommends 600 for Log, which moves frames by up to 1.7 ms. 24000 holds them exactly.
video.mediaTimeScale = rate.mediaTimeScale(recommended: videoOutput.recommendedMediaTimeScaleForAssetWriter)
writer.add(video)
guard writer.startWriting() else { throw writer.error ?? RecordError.writerRefused }
writer.startSession(atSourceTime: firstFrame.presentationTimeStamp)
if video.isReadyForMoreMediaData { video.append(firstFrame) } else { dropped += 1 }
```

1. `videoOutput.alwaysDiscardsLateVideoFrames = false` while recording, `true` otherwise.
2. If `isReadyForMoreMediaData` is false, wait up to 5 ms for ProRes, then drop the frame and count it. Never block longer, and never pretend a missing frame exists.
3. Count three things separately: frames the system dropped (`didDrop`, with its reason from `kCMSampleBufferAttachmentKey_DroppedFrameReason`), frames the writer wasn’t ready for, and failed appends. The recorder finds the first kind from the holes between time stamps, which works because the frame rate is fixed. The engine logs the reasons. More than zero failed appends ends the take as an error.
4. **Audio:** linear PCM, 48 kHz, 24-bit, matching Apple’s own ProRes recordings. AAC for HEVC takes. Samples before the first video frame are dropped or trimmed. At stop, keep accepting audio for up to 0.3 seconds so the last words aren’t cut.
5. **Stop:** mark inputs finished, `endSession(atSourceTime: lastVideoEnd)`, then `finishWriting`. Hold a `UIApplication` background task until it returns.
6. **`AVAssetWriter` in iOS 27** also offers new receiver objects. Use the older append calls shown here: they still work, and other apps have proven them on a phone.

### Log 2 color tags

- Add no `AVVideoColorPropertiesKey` for Log. `recommendedVideoSettings` may already hold one for Log 2: log what it returns and pass it on unchanged. The writer then tags the file from the frames, which carry Apple Log 2 attachments. Setting ordinary color properties makes the encoder convert the picture and destroys the Log signal.
- For frames we render ourselves, attach `kCVImageBufferLogTransferFunctionKey = kCVImageBufferLogTransferFunction_AppleLog2` and `kCVImageBufferYCbCrMatrixKey = kCVImageBufferYCbCrMatrix_ITU_R_2020`, and no primaries and no transfer function.
- HEVC Log 2 uses writer settings made by the app (`OwnLogFrames.videoSettings`), without color properties.
- The phone test reads each finished file back and reports its color tags.

## Pro Video Storage

Space the person reserves in Settings. It is shared by every app, holds only high-data-rate video, and works for an app signed with a free Apple ID. HEVC doesn’t go there.

| State | Test | What the app does |
| --- | --- | --- |
| Not on this phone | `AVProVideoStorage.shared == nil` | Offers HEVC Log 2 only |
| Not set up | `initialCapacity == 0` | Shows a button that calls `openSettings()` |
| Unreadable | `initialCapacity == -1` | Logs it, records HEVC |
| Busy | `!busyReasons.isEmpty` | Waits up to 5 seconds. Starting a take now would fail |
| Nearly empty | under 2 GB, or under 20 seconds at this data rate, whichever is more | Refuses to start, offers refill or HEVC |
| Ready | none of the above | Records |

**ProRes RAW inside the phone works** (iOS 27.4, build 35: 10 seconds in ordinary space with settings made without the URL). iOS’s own advice still says no: `recommendedVideoSettings(…outputFileURL:)` raised *Capturing ProRes Raw codec is supported only on external storage device* on iOS 27.3, and the movie file output said `isProVideoStorageSupported` is false for RAW. Blackmagic Camera records it there all the same, and nobody documents how. So the app tries, in this order, and the log names each step:

1. Settings from the call without the file’s place, then codec and size alone. If the metadata call refuses too, the take is made without it.
2. Pro Video Storage through `AVAssetWriter`. If that is refused, or the take breaks within its first two seconds, `SampleRecorder` starts the file again in ordinary space and stops before the phone is full.
3. The movie file output, with the reserved space turned on while ProRes 422 HQ is set.

*Verify on phone:* bench check 9. `rawWay` says which one worked. On a drive, RAW is what iOS expects.

- During a take, read `remainingCapacity` once a second. At 1 GB or 8 seconds left, whichever is more, stop the take cleanly with the reason `storageLow`. A take that runs out can lose the whole file.
- After each take, once the file is finished, call `replenishCapacity`. It is best effort, may return less than the initial size, and calls back on any queue. Error -11897 means there isn’t enough free space.
- Observe `busyReasons` with key-value observation. It becomes `.replenishing`, `.capturing` or `.adjustingCapacity`.
- Apple writes the take inside the reserved space and moves it to our URL when the writer finishes. *Verify on phone* how long that takes for a 5-minute take, because the screen must not allow a new take meanwhile.

## ProRes RAW

1. Device format `btp2`, 4224 x 3024. Codec `.proResRAW`.
2. Lock white balance at least 0.3 seconds before the first recorded frame. The property says *locked* sooner than the frames do, and one older frame ends the file with error -11891, *White balance mode is not locked*. Lock it before asking for `recommendedMovieMetadata(forVideoCodecType:assetWriterOutputFileType:)`, or it throws. Set the result as `writer.metadata` before `startWriting`. Without it, editing software can’t develop the file correctly.
3. Every connection’s `videoRotationAngle` stays 0. RAW can’t be rotated. Write the angle into the track transform instead: `video.transform`.
4. Zoom stays 1.0. For RAW, iOS only attaches stabilization and lens correction as metadata, so both stay off.
5. **Preview:** add a second `AVCaptureVideoDataOutput`, set `automaticallyConfiguresOutputBufferDimensions = false`, then `deliversPreviewSizedOutputBuffers = true`. Its frames are 4:2:2 and screen-sized. The header calls them usable as proxy video. *Verify on phone* which color tags they carry, and use those tags to pick the decode.

## Photos

1. Log switches the photo output off. Photo mode therefore uses its own format with `.P3_D65`.
2. Before `startRunning`: `photoOutput.maxPhotoDimensions` = the largest entry of `activeFormat.supportedMaxPhotoDimensions`, `maxPhotoQualityPrioritization = .balanced`, `isAppleProRAWEnabled = true` when `isAppleProRAWSupported`, `isResponsiveCaptureEnabled = true` when `isResponsiveCaptureSupported`. Do it after `activeFormat` is set, in the same configuration, because the sizes belong to the format. A shutter longer than 1/30 stretches the frame time here, and that must stay.
3. Per shot, make a new `AVCapturePhotoSettings`. One object can’t be used twice.

| Photo mode | Settings |
| --- | --- |
| `bayer12` | A photo output setup of its own: ProRAW and responsive capture off, 12 MP. Even so, the tested phone listed no Bayer type on any lens (iOS 27.4, build 35), so ProRAW comes on. The phone test asks plain sessions with the `.photo` preset too. `rawPixelFormatType` = the first entry of `availableRawPhotoPixelFormatTypes` that passes `AVCapturePhotoOutput.isBayerRAWPixelFormat`. `photoQualityPrioritization = .speed`. Zoom must be exactly 1.0 |
| `proRAW48` | The first type that passes `isAppleProRAWPixelFormat`, `maxPhotoDimensions` = 8064 x 6048, `.balanced` |
| `heif48` | `AVVideoCodecType.hevc`, `maxPhotoDimensions` = 8064 x 6048, `.balanced` |

4. iOS only promises to keep a custom exposure with `.speed`. ProRAW and HEIF at 13 and 24 mm may come with another shutter and ISO of the same brightness. Compare the photo’s Exif values with the request: more than 5% off in shutter or ISO sets `wasExposureChanged`, and the screen says so.
   iOS accepts a new photo while it is still busy, and then takes it at some later moment. So wait until `captureReadiness` is `.ready`. With `isResponsiveCaptureEnabled`, that is the case while the last photo is still being processed.
5. Skip 24MP. Apple only finishes those inside the photo library.
6. Save `photo.fileDataRepresentation()` as it is. Keep the DNG’s own baseline exposure.

## Stabilization

1. Only for Apple Log 2 video, 16:9 and small open gate, and only when it is chosen. RAW, own Log and photos never have it, and the phone test and the calibration switch it off while they run.
2. `Steadiness` in `CamCore` picks the mode from what the format offers. *Standard* is Apple's `standard`, *Strong* the first of `cinematicExtendedEnhanced`, `cinematicExtended` and `cinematic`.
3. Apple looks ahead, so steadied frames arrive up to a second or two late. The session then gets a second, preview-sized output for the screen and the scopes in `previewOptimized` mode, or `standard` where a format lacks it. The tested phone lists it for 24 and 100 mm but not for 13 mm, where the screen may show more than the file.
4. A take has the frames from button to button, not the ones that arrive in between. `FrameHub` leaves out older frames at the start, and at the stop the engine waits up to 3 seconds for the last ones. `SampleRecorder` keeps 3 seconds of early sound, so sound and picture stay together.
5. If the session doesn't start or record with it, stabilization goes off for that mode and the layout gets its normal tries. It must never mark a layout as broken.
6. No documented way to switch the optical stabilizer off was found. So correcting by gyroscope data afterwards would correct twice, and the export's *Hold still* follows the picture instead.

## Upright and sideways

1. The sensor lies along the long side of the phone. `ScreenTurn` counts the quarter turns from there: 0 with the home side right, 1 upright, 2 with the home side left. The picture turns by 90 degrees clockwise when upright.
2. iOS doesn't turn the screen while the rotation lock in Control Center is on. A landscape-only app never notices the lock, one that also works upright does. So `ScreenTurner` reads gravity itself and allows iOS just the one orientation that fits: `supportedInterfaceOrientations(for:)` of the scene's delegate, which is new in iOS 27 and replaces the app delegate's method, then `setNeedsUpdateOfSupportedInterfaceOrientations` and `requestGeometryUpdate`. *Verify on phone* with the lock on.
3. A file gets the turn that the screen showed (`TakePlan.turn`, `PhotoSidecar.turn`), so it looks like the preview. Only when gravity says exactly the opposite, as with the phone upside down, gravity wins. The phone test passes no turn and goes by gravity alone.
4. A wide picture from a phone held upright would have to be cut out of the tall one: 2160 x 1216 from 4K Log 2, which makes 24 mm look like about 43 mm. The back cameras have no way around it. `setDynamicAspectRatio`, which turns the shape without the phone, belongs to the square sensor of the front camera, and Apple's [session about it](https://developer.apple.com/videos/play/wwdc2026/341/) names only that one. The owner decided against the crop on December 30, 2026.

## Heat, calls, background

| Event | Response |
| --- | --- |
| `systemPressureState` serious | Preview at half size and every second frame, look simplified. Ends a take in our own Log, and one that records a film look |
| critical | Stop the take cleanly, reason `thermal` |
| shutdown | The system stops the camera. Show why |
| `sessionWasInterrupted` | Finish the take with reason `interrupted`. Resume when the interruption ends |
| `runtimeError` with `.mediaServicesWereReset` | Rebuild the session from step 3 |
| Scene goes to `.inactive` | Nothing. Control Center and notifications cause it |
| Scene goes to `.background` | Finish the take, then stop the session |

Set `UIApplication.shared.isIdleTimerDisabled = true` while the camera runs.

iOS mutes haptics while the microphone records. Call `AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)` when the audio session is set up, or the record button can’t be felt.

## Calls that can raise an exception

Wrap these in `ObjC.catching`, check the matching `isSupported` property first, and turn a caught exception into a logged Swift error: every setter on `AVCaptureDevice` for format, color space, frame duration, exposure, focus, white balance and zoom; `addInput`, `addOutput`, `addControl`; `videoSettings`; `recommendedVideoSettings` and `recommendedMovieMetadata`; `usesProVideoStorage`; `startWriting`, `startSession`, `append`; `startRecording`; `capturePhoto`; `maxPhotoDimensions`.

An exception thrown across Swift frames can leak or corrupt state, so keep the wrapped block to the one call. Never wrap a whole function.
