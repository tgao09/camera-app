# v3 to v5: photo, film, extras

Version 3 adds film photos, version 4 brings film effects to video, and version 5 holds the bets that need a fast phone or an SSD. Any of it may be built before tony’s phone checks. A feature whose bench check hasn’t passed stays switched off, with one line in the app that says why.

# Version 3: photo camera

## WP-30 Film engine

**Goal:** the Vogel engine built once, wrapped in Swift, and proven or rejected.

**Needs** WP-00, WP-01. **Read** Film engine. **Owns** `Vendor/FilmEngine/`, `.github/workflows/film-engine.yml`, `scripts/build-film-engine.sh`, `scripts/fetch-film-engine.sh`, `scripts/bake-looks.sh`, `scripts/bake_looks.cpp`, `App/Render/FilmEngine*`, App/Resources/looks.json, `App/Resources/LUTs/film.*.cube`.

1. Run `film-engine.yml` once. Put the release tag and SHA-256 in `Vendor/FilmEngine/version.txt`. If it fails, you get two more runs. After that, go to step 7 and report.
2. `FilmEngineContext`: two instances, `live` and `work`, made off the main thread with `GPU.device` and `GPU.previewQueue` or `GPU.workQueue`. Each owns the lock that **Film engine** describes, and no engine call runs outside it. `work` is made on first use. Use the `shaders-iphoneos` folder on a phone and `shaders-iphonesimulator` in the Simulator.
3. `FilmEngineRenderer: LookRendering`, made with `quality: .live` or `.finish`. `.live` sets `realtime = 1` and uses the `live` context. `.finish` sets it to 0 and uses `work`, and so does `renderStill`. Each instance owns its own stream session. One extra method, encodeLive(\_:linear:output:frameIndex:), takes linear Rec.2020 in RGBA16F for frames we decoded ourselves.
4. Map `FilmSettings` to the engine, and write App/Resources/looks.json by encoding the eight first looks as \[Look\], as the tables in **Film engine** say. `prepareLive` compares the new look with the prepared one. A different size, stock, print, medium, or push and pull prepares the stream again, and until that is done `encodeLive` throws `LookBusy`. Anything else changes only the descriptor and returns at once.
5. Every call checks its status. `LookBusy` isn’t an error. After 3 errors in a row the renderer reports itself broken, and the preview goes back to the normal view with a banner.
6. **FilmEngineProbe** is what bench check 14 calls. For three looks it renders 240 frames at 1280 x 720 and 1920 x 1080 from a synthetic Log 2 color-bar and grey-ramp frame in the real 4:2:2 format, then one 12 MP still. It reports GPU milliseconds, the grey ramp, and whether the bars’ colors change sharply at the right column. The limit for live use is 12 ms at 1280 x 720.
7. **Fallback:** `scripts/bake-looks.sh` makes the same eight looks as `.cube` files on Linux. They are the safety net for a hot phone. `FilmEngine.usable(_:)` puts one in place of each look whose parts are missing, and of all of them when the engine can’t start. Too slow or too hot is up to WP-40, step 4. If bench check 14 says the engine isn’t good for live use, `isGoodForLive` in the report, WP-13 sets `AppSettings.usesFilmEngineLive` to false, and the LUTs are the preview’s looks from then on.
8. Credits: add Vogel, the profiles’ CC BY-SA notice, and the files from `THIRD_PARTY_NOTICES.md` to `App/Resources/licences.json`.

**Done when:** the app builds with and without the framework. In the Simulator, or on the phone if the Simulator’s GPU can’t run it, a grey ramp comes out in rising order and middle grey stays neutral within 0.03. Two more tests: a still in strips equals the same still in one piece within one 10-bit code, seams included, and moving the push and pull slider for 5 seconds during live drawing gives no errors.

## WP-31 Photo mode

**Goal:** the same screen with a shutter button, showing the film look while you frame.

**Needs** WP-15, WP-21. **Owns** `App/Photo/PhotoModel.swift`, `App/UI/Photo/`.

1. The Video and Photo switch applies `.photo(mode)` on the camera, keeps lens, exposure and white balance, and cross-fades the last frame so the change doesn’t flash.
2. The mode strip above the shutter offers *48 RAW* (`proRAW48`, the default), *48 HEIF* and *12 RAW* (`bayer12`), limited to what the lens offers. 48 and 200 mm keep their crop in ProRAW and HEIF. Plain RAW works only at zoom 1, so choosing it there switches to 24 or 100 and says so.
3. Tap the shutter to capture. It accepts the next tap as soon as `isCaptureReady` says so, up to 3 photos in progress. After that it dims until one finishes.
4. When `wasExposureChanged` is true, show for 6 seconds: “iOS changed your shutter to 1/30 and ISO to 1600. Use 12 RAW to keep your values.” with a *Switch* button. The saved sidecar records both sets of values.
5. In the dark, meaning auto exposure at the top of the ISO range or a manual exposure reading more than 1.5 stops under, show the 12 RAW hint before the shot, once per session.
6. The preview shows the active film look on the 8-bit photo stream through WP-40, or the normal view until that is merged. Histogram and false color work. The Log zebras don’t apply here, so photo mode shows stripes where a preview channel is at 253 or above, labelled *preview clip*.
7. A thumbnail of the last photo sits under the shutter. It shows the untouched preview at once and swaps to the finished photo when WP-32 delivers it. Tap to open the viewer: zoom, look strip, *RAW only*, share, delete.
8. *48 HEIF* is Apple’s finished picture. It is saved as it is and gets no film look. The look button is dimmed there and says why.

As built:

- `PhotoFinishing` is the seam to WP-32, described in **Shared contracts**.
- The switch goes back to the last photo mode. The setting only decides the first one. If a lens turns out not to offer a mode, the nearest one comes on and the banner says so.
- The exposure note names only what was set by hand and changed. The hint in the dark waits 1.5 seconds and until no other message is on screen. Both are in `CamCore/Controls/PhotoNotes.swift`.
- The switch waits for photos in progress before it fades, says so in the banner, and the shutter is busy meanwhile. `ModeFade` draws the last frame through the preview renderer and lays it over the screen until the camera has changed.
- The viewer pages through the last 200 photos. It shows up to 4096 pixels on the long side, because a whole 48 MP picture takes 200 MB of memory. A RAW-only photo is developed by iOS for the viewer if at least 1.5 GB is free, otherwise its small built-in picture has to do.
- *Finish RAW photos with the look* in Settings is on by default. Off means that new photos are RAW only.

**Done when:** `AppTests` cover switching modes, the 3-photo limit and the exposure warning on the fake camera. *Phone:* check 13 with real scenes.

## WP-32 Develop the photo

**Goal:** a RAW file becomes a finished film photo in the background, and the RAW is never touched.

**Needs** WP-15, WP-22, WP-30. **Read** Film engine. **Owns** `App/Photo/Develop*`, `App/Photo/Finisher*`, `Shaders/Develop*`, `CamCore/Files/DevelopPlan.swift`.

1. **Save first.** The DNG and its sidecar are on disk before any developing starts.
2. **Neutral RAW:** `CIRAWFilter(imageURL:)`. Turn off everything that makes it look finished:

   | Property | Value |
   | --- | --- |
   | `boostAmount`, `boostShadowAmount` | 0 |
   | `shadowBias` | 0. Its default isn’t 0, and darkens and tints the shadows |
   | `localToneMapAmount`, `contrastAmount`, `sharpnessAmount`, `detailAmount` | 0, each only if supported |
   | `isGamutMappingEnabled` | false |
   | `extendedDynamicRangeAmount` | 2, the most. With 0, the default, iOS squeezes the photo into what a normal screen shows, and the film has no highlights to roll off or to glow |
   | `isHighlightRecoveryEnabled`, `isLensCorrectionEnabled` | true if supported |
   | `luminanceNoiseReductionAmount` | 0.1 for plain RAW, 0 for ProRAW |
   | `colorNoiseReductionAmount` | 0.5 for plain RAW, 0 for ProRAW |
   | `baselineExposure` | leave as it is |
   | `neutralTemperature`, `neutralTint` | only when the photo was shot with manual white balance |

   `CIContext` with working space `extendedLinearITUR_2020` and working format `RGBAh`. Render straight into an `.rgba16Float`, `.private` texture in `extendedLinearITUR_2020`.
3. **Level:** ProRAW and plain RAW may land at different brightness. `developOffsetEV` is one constant per photo mode, 0 to begin with. Bench check 13 photographs the same grey card in both modes and prints the difference.
4. **Film:** `LookRendering.renderStill` in strips of 2,048 rows, with the photo’s stored seed. The strip texture is as wide as the photo and exactly as high as the strip, and the last strip is shorter. After each strip, a compute shader applies the Display P3 curve and writes it into its rows of one 10-bit pixel buffer, `kCVPixelFormatType_ARGB2101010LEPacked`, bound as a `.bgr10a2Unorm` texture. Pass the slider’s grain as it is, because the renderer doubles it. The strip texture needs the usage `.renderTarget`. With a cube look: linear Rec.2020 to the LUT’s input space, then the same shader as live.
5. **Memory:** 48 megapixels needs about 390 MB for the input, 132 MB for the strip and 195 MB for the 10-bit picture, together 720 MB plus what the engine uses itself. Develop one photo at a time. Before starting, check `os_proc_available_memory()`. With less than 1.2 GB free, develop at half size and mark it in the sidecar for a full-size pass later. Free the input texture before encoding.
6. **Finish:** the 10-bit picture, rotated by the DNG’s orientation, written with `CIContext.writeHEIF10Representation` as 10-bit HEIC at quality 0.92, or with `writeJPEGRepresentation` as JPEG if tony picks it in settings. Copy date, lens, shutter, ISO, aperture and focal length from the DNG, and put the look’s name in the description. Don’t write a location.
7. **Queue:** an actor that takes photos in order, survives a restart by looking for photos without a finished file, and waits while a take is recording or the phone is `serious` or hotter.
8. **Change the look later:** the viewer’s look strip re-renders from the RAW with the same seed, first at screen size, then at full size, and replaces only the finished file.
9. Aim for under 3 seconds for 48 megapixels. Record the real time in the sidecar.
10. *Share* offers the finished photo or the RAW. The app never copies anything to the camera roll by itself. A picture gets there only when tony picks Save Image in the share sheet, which needs the add-only permission text in project.yml.

**Done when:** `AppTests` develop a small synthetic DNG or, without one, a linear test texture: the file has the right size, profile, orientation and EXIF, and the same seed gives identical pixels. *Phone:* a 48 MP ProRAW and a 12 MP RAW of one scene match in brightness within 0.3 stops, and developing 10 photos in a row doesn’t kill the app.

As built:

- `PhotoFinisher` is the line of photos, `PhotoDeveloper` renders one. The photo screen talks to the finisher through `PhotoFinishing`, and the sidecar on disk says what is to be made. New photos and changed looks come first, in order, then what is left from an earlier launch. New ones also send a screen-size picture before the full size.
- The finisher is a class with one serial queue and not an actor, because rendering blocks its thread. It stops between strips when a take starts, the phone gets hot or the app leaves the screen, and then develops that photo again from the start. Opening the RAW file and writing the finished one always run to their end.
- The finished file is `P0001_1530_24mm_LOOK-portrait400-print83.heic`, or `.jpg`. The normal view is `LOOK-normal`. A photo has one finished file: a new look replaces it. One that tony deletes in the Files app isn’t made again.
- Memory: the photo, a strip and the picture, plus 480 MB for iOS and the engine. That is 1.2 GB for 48 megapixels and 0.7 GB for 12. Half the width and height of 48 megapixels needs 0.7 GB. A photo that got less than its full size gets another try whenever the app comes back to the front.
- `Application Support/developing.json` counts photos in whose middle the app was ended. After one such end the photo is made at half size first, after two it is left alone until tony picks a look for it. An end in the background doesn’t count.
- If the engine fails, the look’s baked LUT makes the photo, with the app’s own grain, halation and mist, and the log says so.
- The RAW decoder is fixed to version 8. RAW 9 of iOS 27 is much slower, and Apple knows of wrong colors with it in a working space of one’s own.
- For bench check 13: `DevelopRAW.card(in:mode:)` measures a grey card in the middle of a RAW file, and `stops(to:)` compares two. Put the difference in `DevelopRAW.offsetEV`. `brightest` must be well above 1.0 with a lamp in the picture. `limitedCardGreen` and `limitedBrightest` come from the same file with `extendedDynamicRangeAmount` 0: the card should be equally bright, the lamp darker. tony’s first test with 0 gave a `brightest` of only 1.33. `decoder` in the report says how iOS reads the file: version, size, baseline exposure, and whether lens correction is supported.
- `shadowsAndHighlightsReachTheFilmUntouched` in `AppTests` develops greys from 4 stops below middle grey to 4 above. If it fails, its message holds the numbers for all three ranges.

### Why 48 MP ProRAW and not plain sensor RAW

tony likes that Chromagraph works from the RAW data with its own film pipeline. Checked on December 26, 2026:

- Ours is built the same way. iOS only turns the RAW file into plain linear light, and the film engine, a simulation and not a LUT, makes the picture. What stood in the way were Apple’s defaults for highlights and shadows, see the table in step 2.
- Chromagraph’s photos were 12 MP until version 2.0 of December 24, 2026 added a 48 MP RAW option. Its makers don’t publish the kind of RAW.
- Apple offers other apps 48 MP only as ProRAW. Plain Bayer RAW is always 12 MP.
- ProRAW is linear too, but iOS has already merged exposures, removed noise and demosaiced it. No setting undoes that. Published measurements on an iPhone 17 Pro Max in the dark found it about 2.9 stops cleaner than a single Bayer frame, which also had color errors at the edges of the telephoto that ProRAW had corrected.
- So ProRAW stays the default. It has four times the pixels and more latitude, and it is the file tony takes to Lightroom. *12 RAW* is the mode for a single untouched exposure with its natural noise, and it goes through the same film engine.
- `BayerDeveloper` isn’t used for photos. It makes Log 2 video planes, and has no noise reduction or lens correction. Demosaicing 12 RAW ourselves would lose both and change nothing about the look, because iOS hands over linear light either way.

# Version 4: film effects on video

## WP-40 Live film look on video

**Goal:** see a film look at full frame rate while the clean Log file records.

**Needs** WP-22, WP-30. **Owns** `App/Render/LiveLook*`, `Shaders/LiveLook*`.

1. `LiveLookPipeline` sits between the preview renderer and `LookRendering`, implements that protocol itself, and is what AppModel hands to setLookRenderers for both kinds. It picks the engine for film looks and `CubeRenderer` for LUTs.
2. Mist and vignette aren’t in the engine’s live path, so do them here, in linear light, before the film:
   - **Mist:** half-size copy, three more halvings, a 9-tap blur on each, added back as `image + (blur - glowing part of the image) * mist * 0.35`, so the light is spread and not doubled. The threshold is soft and starts at 1.0 linear, so only highlights glow.
   - **Vignette:** multiply by `mix(1, cos4(angle), vignette)`, with the angle from the lens’s 35 mm focal length.
   - With either one on, or for frames that aren’t Log 2, decode the frame ourselves by its `FrameColour` to linear Rec.2020 RGBA16F and use the engine’s RGBA input.
3. LUT looks get their own light grain and halation, so a user LUT can have both. Grain: a tiled 512 x 512 blue-noise texture, a new offset each frame, strongest in the mid-tones, amplitude 0.02 x slider. Halation: the mist blur in red only, threshold 2.0 linear, strength 0.12 x slider.
4. **Heat and time:** at `serious`, or when the rolling GPU time passes 14 ms, step down in this order: mist, engine grain and halation, then the baked LUT of the same look (`FilmEngine.bakedLUT(for:)`). Step back up after 60 calm seconds. Recording always wins over the look.
5. Photo and RAW preview frames aren’t Apple Log. `prepareLive` gets their `FrameColour`. Decode them with it to linear Rec.2020, matching `FrameColour.linearRec2020`, and use the engine’s RGBA input. For a LUT, encode that to the LUT’s input space. The look never touches the recorded buffer.

**Done when:** `AppTests` compare a grey ramp and one highlight with stored results. *Phone:* 10 minutes of 4K Log 2 with *Day 250* on and no dropped frames in the file.

As built:

- The order is mist, halation of a LUT look, vignette, exposure of a LUT look, film or LUT, grain of a LUT look. One set of small blurred pictures serves mist and halation. A look without any of these costs nothing extra, and Log 2 frames then go straight to the engine or the LUT.
- What glows is `over² / (over + 0.5)`, where `over` is the light above the threshold. There is no edge where it starts.
- The vignette counts 35 mm focal length along the diagonal. 48 and 200 mm use their own number, because they are crops.
- The noise is made once in the app with `LiveLookMath.blueNoise`, by taking coarse blotches out of random numbers. One value covers one pixel up to about 2,880 pixels of width and two in a 4K copy. The same `frameIndex` always gives the same grain.
- LUT looks carry their sliders in `Look.effects`. A film look that uses its LUT keeps its exposure and vignette too, so the picture doesn’t jump.
- `LookGovernor` in `CamCore` decides the steps, and skips those that change nothing for the look. Slow means an average above 14 ms over at least 24 and at most 60 frames, measured anew after each step. Hot phones get 20 seconds between two steps. Steps return one at a time, each after 60 calm seconds. If a return fails within a minute, the wait doubles, up to 16 minutes, so the look doesn’t flicker back and forth.
- The shaders ran on Linux as C++ to get the stored results. *Verify on phone:* the time per frame with mist on, and whether 14 ms is the right limit while the GPU runs at a low clock.

## WP-41 Finished copies

**Goal:** a graded, film-look file next to every clean take, made on the phone.

**Needs** WP-25, WP-30, WP-40. **Owns** `App/Finish/`.

1. After a take, if *finished copy* is on and a look is active, add a job to `Application Support/queue.json`. A job holds the take ID, the look from the take’s `TakePlan.look` with its settings, the preset and the seed. The library can also add one by hand, with any look.
2. Read with `AVAssetReader` in `x422` or `x420` 10-bit, unchanged. Render with a second `LiveLookPipeline` in `.finish` quality on `GPU.workQueue`, so it uses the engine’s `work` context and never waits for the preview. Write with `AVAssetWriter`. Audio passes through without re-encoding.
3. Presets: *Share*, HEVC 10-bit at 60 Mbit/s for 4K, the default. *Master*, ProRes 422 HQ. Same size and frame rate as the take. The framing guide can crop it, off by default.
4. Color: convert linear P3 to Rec.709 primaries, clip softly, encode with a power of 1/2.2, and tag Rec.709 primaries, transfer and matrix. 2.2 is a compromise between how Windows and the iPhone show Rec.709. Check C compares both screens, and one constant changes it.
5. ProRes RAW takes can’t be read this way unless iOS decodes them. Try once per iOS build, and otherwise hide the option for RAW takes and say why.
6. Run only while the app is open, one job at a time, and pause when recording starts, photo developing is waiting, or the phone is `serious` or hotter. iOS stops GPU work in the background, so on leaving the app, cancel the job, delete its partial file and put it back in the queue.
7. Keep the screen on while a job runs with the app in front. Show progress per job and an estimate from the last job’s speed.
8. WP-02’s TakeName gives the file name, for example `A003_1530_24mm_LOOK-day250-print83.mov`, and written under a temporary name until it is complete.

**Done when:** `AppTests` finish a 48-frame synthetic clip: same frame count, same duration, right tags, audio untouched, and a cancelled job starts again. *Phone:* a 1-minute take, compared with the preview.

As built:

- `FinishQueue` in `CamCore/Finish` is the queue, `FinishStore` its files, `FinishModel` decides when it runs, `FinishWork` reads and writes one copy, and `FinishRenderer` with `Finish.metal` makes its frames.
- Photo developing goes first: the queue waits while `photoFinisher.isBusy` is true. A pause for a take, photos or heat keeps the copy where it is. Only leaving the app starts it over.
- A color that Rec.709 can’t show moves towards its own grey and keeps its brightness. That starts softly at 90% of the way to the edge. Greys stay exact.
- The bit rate of *Share* follows the picture size, with at least 8 Mbit/s, and grows above 30 fps.
- Every track is read by its own `AVAssetReader`, because the outputs of one reader wait for each other. The reader is asked for wide color, so that iOS doesn’t convert the Log picture on the way.
- The noise of frame *n* is number seed + *n*, so the same job made again has the same grain.
- A copy starts only if 4 GB stay free after it. One that fails stays in the queue with its reason, *Try again* and *Remove*. A job whose take was deleted disappears. If the app ends twice in the middle of the same copy, that one waits for *Try again*. Time in which the copy itself was waiting doesn’t count.
- ProRes RAW counts as unreadable if the reader refuses the format, delivers no frame, or frames without color tags. Another error only stops that one copy. Those takes then get no automatic copy until iOS changes, and the library says why.
- The app keeps the screen on whenever it is in front, so a copy needs nothing of its own.
- Copies by hand: hold a take in the library. Takes on a drive get no copies, because the app can’t read them later. The queue is on top of the library, and the drawer has a row while there is one.
- The shaders ran on Linux as C++ and match `FinishColour`. *Verify on phone:* that Log frames come out of the reader unconverted, ProRes 422 HQ written in the app’s folder, whether iOS reads ProRes RAW, the speed, and that the preview stays smooth meanwhile.

## WP-42 Look library and sliders

**Goal:** all the looks and seven sliders, for photos and video.

**Needs** WP-22, WP-32. **Owns** `App/UI/LookEditor/`, `App/Resources/looks.json`. It takes over `LooksModel.swift` and `App/UI/Looks/` from WP-22.

1. `looks.json` comes from WP-30 and holds the table from **Film engine** with default settings per look. `CamCore` has a test that parses it.
2. Sliders: exposure -2 to 2 stops, print light -2 to 2, push or pull -2 to 2, grain 0 to 2, halation 0 to 2, mist 0 to 1, vignette 0 to 1. Double-tap a slider to reset it. Changes show in the live picture at once. Push and pull needs a new prepare, so while a finger drags it send a value at most every 250 ms, and the last one when it lifts.
3. A changed look shows a dot and offers *Save as new*. Saved looks go to `Application Support/Looks/<id>.json`, with a name tony types. Built-in looks can’t be changed or deleted.
4. User LUTs work on photos as well as video, with grain and halation sliders of their own.
5. *Compare*: press and hold on the picture shows the normal view.

**Done when:** screenshots show the strip and the editor. `AppTests` cover saving, resetting and reloading.

As built:

- The editor takes the place of the dial: name and buttons, one chip per slider, and one wide slider for the chip that is picked. It opens with the slider button of the strip or by swiping up on a look. The value moves by as much as the finger does, so it never jumps when a finger lands.
- Steps are a tenth of a stop, or a hundredth. LUTs have no print light and no push or pull. They get *Strength* instead, which mixes them with the normal view.
- Moved sliders belong to the look, count for video and photo, and survive a relaunch until they are saved or reset. `LooksModel` keeps them apart from the look, so a built-in look never changes itself. *Save as new* puts the old look back to how it was. A look tony saved can also take the changes with *Save changes*.
- Saved looks stand between the app’s looks and the LUTs, by name. The ID in the file name comes from the first name and stays when the look is renamed. A file that can’t be read stays where it is, a new look never takes its ID, and the app says so.
- An imported LUT that a saved look uses can’t be deleted before that look. A new answer to what a LUT expects also counts for the saved looks made from it.
- While the preview uses the LUT of a film look, because the phone is hot or the engine is switched off, print light and push or pull don’t show. Photos and finished copies still get them.
- Comparing works while the strip or the editor is open and a look is active, but not in the basic preview. Otherwise a hold locks the focus.
- Photos get mist, halation, vignette, exposure and grain of a LUT look in one pass per strip, `liveLookPhoto`. The glow comes from small pictures of the whole photo, at most 960 wide, so the strips fit together and a photo glows as wide as in the preview. Grain spreads over several pixels of a large photo. The noise between them is blended, which takes contrast away, so the amplitude is 1.7 times higher there.
- The shaders ran on Linux as C++: a photo of 256 x 144 gives exactly the live picture, and strips give exactly the whole photo.
- *Verify on phone:* the feel of the slider and of the hold, push and pull without stutter, grain and halation of a LUT on a 48 MP photo beside the preview, and the time and memory for it.

## WP-43 Scopes and grid

**Goal:** exposure tools a colorist would trust.

**Needs** WP-12, WP-21. **Read** Colour and clipping. **Owns** `App/Render/Scopes*`, `Shaders/Scopes*`, `App/UI/Scopes/`, `ScopesModel.swift`.

1. **Histogram:** a compute shader counts 256 bins of R’, G’ and B’ from the Log codes on every fourth pixel, at 12 updates a second. The horizontal axis is stops, from -8 to +7 around middle grey, with a mark at 0 and one at the clip point from the calibration.
2. **False color:** is already drawn by WP-12, with the bands that **Colour and clipping** defines. Add the switch and a legend at the edge of the picture.
3. **Grid:** thirds, plus a level line from Core Motion that turns green within 0.5 degrees. Core Motion’s device motion needs no permission text.
4. In photo mode the histogram uses the preview stream and says *preview*.
5. All three are hidden until switched on in the drawer, and stay as they were at the next launch.
6. Total GPU time under 1.5 ms.

**Done when:** `AppTests` feed a ramp with known values: every patch gets the right false color, and the histogram peaks land in the right bins.

As built:

- The shader reads every fourth pixel of every fourth row. The 256 bins are equal steps of the Log code. `StopAxis` in `CamCore/Scopes` lays them out in stops, spreading the few codes near black over the many columns they cover. Everything below -8 stops is in the first column. Codes end at +6.1.
- Frames that aren’t Log 2 are first turned into Log 2 codes, like for the zebras. The histogram says *preview* in photo mode and *estimated* in RAW modes.
- One mark shows the lowest clip point of the three channels. Photo mode has none, because the measured clip point doesn’t belong to Apple’s finished picture.
- Full height is the tallest column inside the axis, but at most 8 times the average. A large flat area then runs over the top and doesn’t flatten the rest.
- The legend and the histogram stand side by side at the left edge of the picture, below the status labels. Their places are in `MainLayout`. Both disappear while there are no live frames. The grid stays, in the basic preview too.
- The level line is hidden while the phone points within 15 degrees of straight up or down, where nothing on the screen is level.
- The histogram’s average GPU time over its first 60 frames is written to the log as *Histogram GPU time*. *Verify on phone:* together with the overlay it must stay under 1.5 ms.

# Version 5: maybe

## WP-50 Our own open gate Log

**Goal:** 4224 x 3024 Log 2 without Apple’s processing, in a file a quarter the size of RAW.

**Needs** WP-13, WP-14, WP-25. **Owns** `App/Record/OwnLog*`.

1. Hide the mode unless bench check 12 passed on this phone and bench check 9 found the RAW frame’s color matrix and levels.
2. `OwnLogRecorder: TakeRecording`, which `RecorderFactory` returns for the mode `ownLogOpenGate`, needs the `rawDual` layout because no other one delivers Bayer frames. It develops each frame with `BayerDeveloper` into a 10-bit 4:2:0 buffer from its own `BayerOutputPool`, and appends it. Never more than 3 frames in flight. A late frame is dropped and counted.
3. HEVC Main 10 at 250 Mbit/s, about 1.9 GB a minute, tagged as Apple Log 2 the way **iOS camera rules** describes. Write to the app folder. If check 6 shows that Pro Video Storage takes ProRes written by `AVAssetWriter`, offer ProRes 422 HQ there too.
4. No stabilization, no lens correction, no noise reduction. Say that in the mode’s description, and call it *experimental*.
5. Stop cleanly at `serious` heat or at 1% dropped frames, keeping the file.

As built:

- `OwnLogOffer` in `CamCore` turns the bench’s results into a yes, or a no with a reason. `useResults` keeps the answer in `AppSettings.ownLog`, and it holds for one iOS build. The row *Open gate, own Log* in the settings shows it. The camera never lists or starts a mode that isn’t allowed. Only the bench, which names a layout, may.
- The white balance gains have to come with every live frame, because those of a file would tint the picture. Pattern, levels and color matrix may come from the RAW file that check 9 decoded. That file was made at 24 mm, so then the mode is offered on that lens only. Check 9 looks at the live frames before it records, so a phone without Pro Video Storage can still offer own Log in HEVC.
- Check 12 has to pass as a whole. So a failed ProRes part hides HEVC too, although the report shows each part.
- 25 and 30 fps are offered only if check 12’s 95th percentile, 30 ms at most for 24 fps, is lower in the same proportion. A codec is offered only if check 12 recorded frames with it, and ProRes only if check 6 passed as well.
- `OwnLogRecorder` does everything but the picture: at most 3 frames in flight, counting, sound, and the file through `SampleRecorder`. The picture comes from a `TakeFrameMaking`, here `OwnLogFrames`. WP-51 needs only another one of those.
- Lost frames are gaps, frames that came while 3 others were on the way, frames the GPU failed on, and frames the writer didn’t take. The take ends when they pass 1% of the frames so far, counted as at least 20 seconds’ worth, so that one hiccup doesn’t end it. Frames lost while the file is being opened are in the take’s count, but not in the 1%. The result is `TakeResult.tooSlow`, or an error if most of them failed.
- The capture engine ends the take at `serious` heat (`VideoMode.isTooHot`), and refuses to start one.
- A failed take never switches `rawDual` off, because there is no other layout for this mode.
- *Verify on phone:* bench checks 9 and 12, a 60-second take, colors next to Log 2 of the same lens, HEVC Main 10 at 4224 x 3024 and 250 Mbit/s, heat, and whether every live frame has its gains.

**Done when:** `AppTests` push 48 synthetic Bayer frames through to a playable file. *Phone:* a 60-second take with under 0.5% dropped frames, and colors close to Log 2 from the same lens.

## WP-51 Baked-in look

**Goal:** skip the finishing step when tony knows they want the look.

**Needs** WP-40, WP-50. **Owns** `App/Record/BakedLook*`.

1. A switch per mode, off at every launch: *Record the look into the file*. The red record button gets a film-strip ring while it is on, and the kind in the file name is `BAKED`.
2. The switch sets `TakePlan.bakesLook`, and `RecorderFactory` then returns the baked recorder, an `OwnLogRecorder` with `BakedLookFrames`. It reuses WP-50’s writing code with a `.live` quality pipeline in front of the encoder, takes the look from `TakePlan.look`, and works only on the Log 2 stream in the `singleStream` layout. Hide the switch in RAW modes. Rec.709 tags, as in WP-41.
3. If the pipeline would have to step down, stop the take and say so. A take never changes look halfway.
4. There is no clean copy, and the first use says that in one sentence with *OK*.

As built:

- `BakedLookFrames` is the `TakeFrameMaking` that draws the look, and `OwnLogRecorder` does the rest. The last step on the GPU, `FinishPasses`, is the one finished copies use, and so are the tags and data rates.
- *Would have to step down* has its own measure. The pipeline itself runs as `.finish`, so it never simplifies. `LookPace` in `CamCore` takes the GPU’s average over the last frames, and the take ends when it passes 30 ms at 24 fps, the limit of our own Log. The preview’s 14 ms is for a small picture that has to share the GPU, and a 4K look would nearly always pass it. The first 24 frames only count. The file is kept, with `TakeResult.tooSlow`.
- The film engine draws with `FilmEngine.Quality.recording`: the fast tables of `.live`, but in the context for background work, where it waits its turn. In the live context, the preview could turn its frames away.
- At `serious` heat a take ends, or doesn’t start, only if its look gets simpler with heat (`Look.getsSimplerWithHeat`): a film look, or a LUT with mist, halation or grain. A plain LUT goes on until `critical`.
- Without a look, or in the basic preview, the take is a clean one and the ring is off. The row says that a look is missing.
- The look can’t be changed during such a take. The preview keeps showing the one in the file, and the looks button and Camera Control say why. Its vignette stays that of the first crop, also after a change to 48 mm.
- An anamorphic take is written stretched, and the library doesn’t stretch it again. Gate weave is in the file. The framing guide crops nothing.
- *Verify on phone:* 2 minutes at 24 fps with a LUT and with a film look, the GPU time at 4K, heat, colors next to the preview and to a finished copy, and a 5108 x 2160 file in both codecs.

**Done when:** *Phone:* 2 minutes at 24 fps without dropped frames.

## WP-52 External SSD and high frame rates

**Goal:** record to a USB-C drive, and at up to 120 fps when one is connected.

**Needs** WP-25. **Owns** `App/Store/External*`.

1. If `AVExternalStorageDeviceDiscoverySession.isSupported`, watch `externalStorageDevices`. Ask once with `requestAccess`. Show the drive’s name and space, and show any `reasonsNotRecommendedForCaptureUse` as a warning.
2. The place to record is a choice: *Phone, fast space*, *Phone*, *SSD*. Remember it and fall back to the phone, with a banner, when the drive is gone.
3. Get the file location from `nextAvailableURLs(withPathExtensions: ["mov"])`, and bracket every access with `startAccessingSecurityScopedResource`. iOS names these files itself, so put our name in the sidecar.
4. Ask for writer settings with the version that takes an `outputFileURL`, because iOS allows more on a drive.
5. Offer 60, 100 and 120 fps ProRes only while a drive is connected and only if the format list has them. The shutter angle follows the frame rate.
6. **Unplugged during a take:** stop, keep what was written, tell tony, and try to recover the file when the drive returns. On a drive, write 10-second fragments: Apple recommends at least that for external storage. At most the last 10 seconds are lost.

As built:

- The drawer has a row *Record to*. Inside the phone the codec decides between the two places, because iOS takes only ProRes into the fast space. So *Phone* switches to HEVC and *Phone, fast space* to ProRes. *SSD* takes both.
- iOS asks for permission when *SSD* is chosen for the first time. Developers report that it doesn’t always call back, so the app also watches the status.
- The choice stays *SSD* while the drive is away. Takes go to the phone meanwhile, and to the drive again when it is back.
- `FormatChoice.driveModes` lists 60, 100 and 120 fps for 4K Log 2, small open gate and RAW, as far as the format list has them. They are in `LensCapabilities.driveModes` and appear in the mode sheet only while takes go to the drive. If it goes, the mode changes to the nearest one for the phone.
- The take’s details stay on the phone, with the drive’s name, the file’s place and a bookmark in `drive`. The library lists the take and says where its file is, but doesn’t play, rename or share it. *Remove* deletes only the entry. No finished copy is made from a drive.
- An unplugged take ends with `TakeResult.driveLost`. When a drive comes, the app looks for the file of every take without a proper end, and marks it *recovered* if it has at least one second. The same happens after a crash.
- A file is looked for by its bookmark. Its plain path counts only on the drive with the same ID, because every drive has a `DCIM/100APPLE/IMG_0001.MOV`.
- Closing a file on a drive may take 20 seconds. After that the take ends as failed, so that a missing answer from iOS can’t block the camera.
- A failed take on a drive never switches a capture layout off, because the drive is the likelier cause.
- Of a drive, 20 seconds must be free to start, and 8 to go on, but at least 4 and 2 GB.
- *Verify on phone:* the permission question, whether the bookmark still opens the file after the drive was away, whether the first fragment on exFAT survives a pulled cable, dropped frames at 4K 120, and whether iOS ends the writer quickly when the drive is gone.

**Done when:** `AppTests` cover choosing, losing and regaining a fake drive. *Phone:* only if tony owns a USB-C SSD.

## WP-53 Gate weave and anamorphic

**Goal:** two finishing touches.

**Needs** WP-41. **Owns** `App/Render/Weave*`.

1. **Weave:** the finished copy moves by smooth noise, up to 0.12% of its width sideways and 0.08% of its height up and down, slower than 2 Hz, with a 0.3% zoom so no edge shows. Off by default. It uses `FilmSettings.gateWeave` and the job’s seed.
2. **Anamorphic:** 1.33x and 1.55x squeeze. The preview and the guides stretch the picture through `PreviewSettings.desqueeze`. The clean file stays as shot, with the factor in the sidecar. The finished copy is written stretched, at even sizes.

**Done when:** `AppTests` check that weave stays inside its limits and that a circle filmed through a 1.33x squeeze is round in the finished copy.

As built:

- `GateWeave` in `CamCore/Finish` is a sum of four slow sine waves per direction, so it can’t break its limits. `Finish.metal` moves the picture with a cubic filter, because a linear one would make it softer and sharper again as it moves. Without weave every pixel is read as it is.
- *Gate weave* is the eighth slider of a film look. LUTs have none. The live picture and photos don’t move, and a message says so when the slider is picked.
- The drawer has a row *Anamorphic lens*, locked during a take and kept in `AppSettings.desqueeze`. It counts for video only: photos aren’t stretched, on the screen or in the file.
- `TakePlan.squeeze` holds the factor, nil for an ordinary lens. Read `TakePlan.desqueeze`, which is always usable.
- The copy’s look is drawn at the stretched size, as in the preview, so grain and glow stay round. The crop to a framing guide is worked out on the stretched picture. 4K at 1.33x becomes 5108 x 2160, RAW open gate at 1.55x 6548 x 3024.
- The basic preview, the library’s small pictures and the player stretch a take too. A finished copy is never stretched twice.
- *Verify on phone:* whether the encoders take the wide sizes in both presets, memory and speed for a stretched RAW take, and the basic preview with a lens on.

## WP-60 Clear names, exports and defaults

tony asked for this after the first long phone test. Where it differs from a section above, this one counts.

1. **Words:** *Preview look* is only on the screen, *Recorded look* goes into the file, *Exports* are files made from a take afterwards. *Effects only* is the look without film or LUT. The app never says *finished copy* any more, though the code still does.
2. **Defaults:** ProRes 422 LT, grain 25, no automatic exports for video or photos. HQ stays in the list. `AppSettings.version` 2 moves old settings once.
3. **Export screen:** `MakeCopyScreen`. *Log 2, to grade* is `FinishPreset.log`: it stays Apple Log 2 in ProRes 422 LT and gets only light effects (`Look.log(_:)`: halation, mist, anamorphic). *Graded video* is any look with its sliders, as *Share* or *Master*.
4. **Log export:** `encodeLight` gives linear Rec.2020, `finishLogLuma` and `finishLogChroma` turn it back into Apple Log 2 in Apple’s wide gamut. With nothing added every code comes out as it went in, within 3 of 1023.
5. **Shapes:** guides and crops are 4:3, 16:9, 2.39:1, 9:16 and 1:1. 4:5 is no longer offered, but old takes keep it.
6. The photo histogram has a mark for clipped white.
7. Anamorphic lenses are no longer desqueezed: the drawer row is gone and `AppSettings.desqueeze` stays 1. `TakePlan.squeeze` is kept for old takes.

## WP-61 One library

`LibraryItem` is a photo or a take. `LibraryScreen` shows both by day, with a filter, multiple selection, sharing, exporting and deleting. `PhotoViewer` fills the screen, a tap hides everything else, a swipe goes on. `LookTray` puts looks and sliders under a photo or a video. For a take `TakesModel.setLook` keeps the look in the sidecar, and the file itself never changes.

## WP-62 Anamorphic look, exports that hold still

1. **Anamorphic** is a slider, `LookSlider.anamorphic`, in `LookEffects` and `FilmSettings`. It is stored only when it isn’t 0, so older files stay readable. It exists for video only, and `Look.forPhotos` takes it out for the photo preview.
2. The bend is `LiveLookMath.bent`: corners stay where they are, so no black edge shows. The flare is made at a quarter of the size. tony reviewed three pictures of it on 27 Dec and then closed the subject: **no more changes unless tony asks**. It must not read as a horizontal bloom filter, and not as a laser either:
   - *Start:* `LiveLookMath.flareStrength` rises from 0.5, is still tiny at diffuse white and reaches full strength where a lamp clips. There is no threshold with a step.
   - *Thin:* the light is blurred along each column until every lamp has one peak, and only the peak stays (`liveLookLensRidge`). Bright and large lamps get a slightly thicker line, and a soft layer around it that takes its light from the core. A window or a sky has no peak and makes no flare.
   - *Falloff:* four rows (`flareSteps`), each wider and weaker than the one before. Bright at the lamp, a fast drop, a long weak tail.
   - *One flare for a chandelier:* the two wide rows are also softened upright, so the lines of lamps close together in height melt into one. Don't look for the peak after the spread along the row: that bends lines from lamp to lamp.
   - *Uneven:* slow waves in strength, color and thickness, other scales for the wide rows, two dimmer tilted lines beside it (`secondShare`), and less strength towards the corners. All of it depends on the place alone, never on chance or time, so nothing flickers.
   - *No fog:* no glow around lamps. Mist is there for glow.
   - *Color:* the lamp's own by default. *Flare tint* blends in the color of a coating (*Flare color*, usually blue), little near the lamp and fully far away. A clipped lamp is white in the file, so its own color comes from the light right around it.
   - The outer sides get up to 3 pixels of 1600 softer.
3. **Hold still** is `FinishJob.holdsStill`. `FinishWork.measure` reads the take once. `SteadyTracker` compares every frame with one frame of the start at 480 pixels of width (shift, turn and growth, by Lucas and Kanade’s inverse way, moving people are left out by weights), so a shot from one spot doesn’t drift. `SteadyPlan` then picks one place for all frames if 20% of zoom is enough, and otherwise the widest smoothing that fits into 12%.
4. `Steady.metal` moves the planes of the file before any look with a sharp cubic filter, so grain and vignette stay in place and Log exports hold still too. A crop leaves room to move, so 2.39:1 needs less zoom.
5. **Straighten lines** is `FinishJob.straighten`, 0...1, set by eye. It is in the same step, so the picture is only resampled once.
6. An export that doesn't stand still says so, and why, at the export in the library: too far, or more than 5% of the frames couldn’t be followed, or the tracker had to start anew on another picture (`SteadyPlan.problem`, `FinishedExport.note`).
7. *Verify on phone:* the speed of the first reading, whether the hold looks like a tripod at 24 and 85 mm, whether the streaks of warm and cold lamps look like the lamps' own light, and how far *Straighten lines* has to go at 13 mm.

## WP-63 Photo crops, exports that end

1. Photos have the frames of video: 4:3, 16:9, 2.39:1, 9:16 and 1:1 as lines in the preview (not in *HEIF 48*, which has no export). The first frame that is on goes into the sidecar as `framing` and crops the finished picture along its long side. The RAW file always keeps the full picture, and the viewer has a row to change the crop later.
2. The orange mark in the photo histogram is where the preview turns white, and it says *clips*. The RAW file keeps more above it, and the histogram says so.
3. `AVAssetReader` ends a sound track with an empty buffer without a time. `CMTime` sorts that behind everything, so `FinishSound` must leave it out, and it must mark the writer's sound input as finished as soon as the track has ended. Otherwise `AVAssetWriter` holds the picture back and the export stops with *The copy stopped moving* (builds 15 to 23).
4. When the anamorphic slider is above zero, a chip beside it switches the 2.39:1 frame.

## WP-64 Stabilization while recording

1. The drawer has *Stabilization*: Off (default), Standard and Strong, for Apple Log in 16:9 and open gate. `Steadiness` in CamCore picks Apple's mode from what the format offers: `standard`, or the first of `cinematicExtendedEnhanced`, `cinematicExtended` and `cinematic`. The app has no stabilizer of its own for this. RAW and photos are never steadied.
2. Apple looks ahead, so steadied frames arrive late. The session then has a second, preview-sized output for the screen and the scopes, in Apple's `previewOptimized` mode. tony's report lists that mode for 24 and 100 mm but not for 13 mm, where the screen uses `standard` and shows more than the file.
3. A take has the frames from the button to the button, not the ones that arrive in between. `FrameHub` leaves out older frames at the start, and at the stop the engine waits up to 3 seconds for the last ones. `SampleRecorder` keeps 3 seconds of early sound for the same reason, so sound and picture stay together.
4. If the session doesn't start or record with it, stabilization goes off for that mode and the layout gets its normal tries. It must never mark a layout as broken.
5. The test bench and the calibration always run without it, and turn it on again at the end.
6. *Hold still* (WP-62) works on steadied takes too, but the two crops add up. For a locked-off shot, record with Off and hold it still in the export.
7. *Verify on phone:* the log line *stabilization* names the modes that iOS really runs. Whether the screen shows the same edges as the file. How long a take needs to start and stop. Sound against a hand clap. Dropped frames and heat with 422 HQ at 30 frames.

## WP-65 Where exports go

tony, 27 Dec: "where does procam export to? i dont see it in my camera even though the progress bar went to 100% and the job disappeared?"

1. An export lies beside its take, in *Takes* and the folder of the day. It never goes into Photos by itself.
2. When it is done, it stays on top of the library under *Finished exports* with its place in the Files app and its name, and with *Play*, *Share* and *Save to Photos*, until it is taken off the list or its file is gone. The queue file keeps the last ten.
3. *Save to Photos* asks only for the right to add. A refusal is shown at the export, with the way to Settings, and never only in the log.
