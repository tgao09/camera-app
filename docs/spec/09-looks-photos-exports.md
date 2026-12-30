# Looks, photos and exports

## Photo mode (WP-31, 63)

- The strip above the shutter offers *48 RAW* (ProRAW, the default), *48 HEIF* and *12 RAW* (plain Bayer), as far as the lens has them. 48 and 200 mm are crops that *12 RAW* doesn't have, so choosing it there goes to 24 or 100 mm and says so.
- Up to 3 photos may be in progress. The switch to another mode waits for them.
- iOS may change a chosen shutter or ISO in the 48 MP modes. The app then says what changed and offers *12 RAW*, which keeps the values. In the dark it says so before the shot, once until the app is closed.
- The live picture shows the preview look on Apple's 8-bit photo stream. The orange mark in the histogram is where that preview turns white, and it says *clips*. The RAW file keeps more above it.
- *48 HEIF* is Apple's finished picture. It gets no look and no crop, and the looks button says why.
- The first aspect ratio guide goes into the photo's sidecar as `framing` and crops the finished picture. The RAW file keeps the full picture, and the crop can be changed in the viewer.
- New RAW photos are RAW only, unless *Export every RAW photo with its look* is on. Picking a look or a crop in the viewer develops the photo. *RAW only* deletes the finished picture again.
- The viewer shows up to 4096 pixels on the long side, because a whole 48 MP picture takes 200 MB of memory.

## Develop the photo (WP-32)

A RAW file becomes a finished picture in the background, and the RAW is never touched. The DNG and its sidecar are on disk before anything starts.

1. **Neutral RAW.** `CIRAWFilter` is only the decoder. Everything that makes the photo look finished is off:

   | Property | Value |
   | --- | --- |
   | `boostAmount`, `boostShadowAmount` | 0 |
   | `shadowBias` | 0. Its default isn’t 0, and darkens and tints the shadows |
   | `localToneMapAmount`, `contrastAmount`, `sharpnessAmount`, `detailAmount` | 0, each only if supported |
   | `isGamutMappingEnabled` | false |
   | `extendedDynamicRangeAmount` | 0. More stretches the highlights beyond what the file holds |
   | `isHighlightRecoveryEnabled`, `isLensCorrectionEnabled` | true if supported |
   | `luminanceNoiseReductionAmount` | 0.1 for plain RAW, 0 for ProRAW |
   | `colorNoiseReductionAmount` | 0.5 for plain RAW, 0 for ProRAW |
   | `baselineExposure` | leave as it is |
   | `neutralTemperature`, `neutralTint` | only when the photo was shot with manual white balance |

   **Light above white:** ProRAW holds only a little of it. The file's own white lands at 2 to the power of its baseline exposure, which was 0.42 and 0.67 stops in the two files looked at, so 1.3 to 1.6 times white. A ProRAW read byte by byte has no tag that names more range. With `extendedDynamicRangeAmount` at 2, the brightest value of the first file was 7.28 and its white wall 3.86. With 0 they were 1.33, which is the file's white, and 1.06. So 2 invents light: the wall lands 1.5 stops above the most the file can hold, and 1.9 above where 0 puts it. Builds 16 to 46 used 2, so a look put on a ProRAW with them may have highlights that are too bright. The RAW file itself was never touched. To make such a photo again, choose *RAW only* and then the look, because choosing the same look twice does nothing.

   Still open is whether 0 bends the highlights softly just below the file's white. Check 13 reports `file` (the DNG's own values), and `tones` and `stretchedTones` (the light that 1% to 99.9% of the picture stay below, with 0 and with 2). To prove it, compare two ProRAWs of one scene a known number of stops apart: that distance should hold in the highlights too. The test with synthetic plain RAW files, which is straight up to three times white with 2, now asks the same of 0.

   **Lens correction:** Apple's decoder reports *not supported* for ProRAW at 24 mm, so the switch does nothing there. The file read byte by byte also carries no instructions for it (no `OpcodeList`). Whether iOS corrected the picture before it wrote the file is unknown. 13 and 100 mm weren't looked at.

   The decoder is fixed to version 8. RAW 9 of iOS 27 is much slower, and Apple knows of wrong colors with it in a working space of one's own. The result is linear Rec.2020 in 16-bit float.
2. **Level.** ProRAW and plain RAW may land at different brightness. `DevelopRAW.offsetEV` evens that out. It is 0 until bench check 13 has measured it.
3. **Look.** `renderStill` in strips of 2,048 rows, with the photo's stored seed, so the same photo always gets the same grain. If the engine fails, the look's baked LUT makes the photo, and the log says so.
4. **File.** Turned upright, cropped, and written as 10-bit HEIC in Display P3 at quality 0.92, or as JPEG if that is set. Date, lens, shutter, ISO and aperture come from the DNG, the look's name goes into the description. No location is written.

- `PhotoFinisher` is the line of photos, `PhotoDeveloper` renders one. New photos and changed looks come first, then what an earlier launch left. It is a class with one serial queue and not an actor, because rendering blocks its thread.
- It stops between strips when a take starts, the phone gets hot or the app leaves the screen, and develops that photo again from the start later.
- **Memory:** 48 megapixels needs about 1.2 GB, with 480 MB of it for iOS and the engine. With less, the photo is made at half size and again in full later. `DevelopPlan` decides.
- `developing.json` counts photos in whose middle the app was ended. After one such end the photo is made at half size first, after two it is left alone until a look is picked for it.
- A photo has one finished file, and a new look replaces it. One that was deleted in the Files app isn't made again.

### Why 48 MP ProRAW and not plain sensor RAW

- Apple offers other apps 48 MP only as ProRAW. Plain Bayer RAW is always 12 MP.
- ProRAW is linear light too, so the film engine gets the same kind of input from both. But iOS has already merged exposures, removed noise and demosaiced it, and no setting undoes that.
- Published measurements on an iPhone 17 Pro Max in the dark found ProRAW about 2.9 stops cleaner than a single Bayer frame, which also had color errors at the edges of the telephoto.
- *12 RAW* is there for a single untouched exposure with its natural noise.
- `BayerDeveloper` isn't used for photos. It makes video planes and has no noise reduction or lens correction.

## The three kinds of look (WP-30, 42, 60)

| Kind | On screen | Drawn by |
| --- | --- | --- |
| Film simulation | Eight looks, see **Film engine** | The Vogel engine, or a baked LUT |
| LUT | Imported `.cube` files | `CubeRenderer` |
| Effects only | *No film* | A neutral LUT that equals the normal view |

Sliders are `LookSlider` in `CamCore`:

| Slider | Range | For |
| --- | --- | --- |
| Exposure | -2 to 2 stops | All |
| Print light, Push or pull | -2 to 2 stops | Film simulations |
| Strength | 0 to 100 | LUTs and *Effects only*: the mix with the normal view |
| Grain, Halation | 0 to 200 | All |
| Mist, Vignette | 0 to 100 | All |
| Anamorphic, Flare tint, Flare color | 0 to 100 | All, video only. The flare sliders show only when they do something |
| Gate weave | 0 to 100 | Film simulations, video only, and not in the live preview |

- The editor takes the place of the dial. A value moves by as much as the finger does. Double-tap resets a slider.
- Moved sliders belong to the look, count for video and photo, and survive a relaunch until they are saved or reset. Built-in looks never change themselves.
- *Save as new* writes `Application Support/Looks/<id>.json`. The ID stays when the look is renamed. An imported LUT that a saved look uses can't be deleted before that look.
- Which looks the bars show is chosen in the Film Fridge, see **Screens, takes and library**.
- *Compare:* hold the picture while the bar or the editor is open.

## Live looks on video (WP-40, 62, 63)

`LiveLookPipeline` sits between the preview and the look renderers and works in linear light. The order is anamorphic lens, mist, halation of a LUT look, vignette, exposure of a LUT look, film or LUT, grain of a LUT look. A look without extras costs nothing extra. `LiveLookMath` in `CamCore` is the reference for the shaders, so change numbers in both.

- **Mist and halation** are described below. A film simulation gets its halation from the film engine instead.
- **Vignette** follows the lens's 35 mm focal length.
- **Grain** of a LUT look is a tiled blue-noise texture with a new place each frame, strongest in the mid-tones. The same frame number always gives the same grain. On photos it spreads over several pixels, with 1.7 times the amplitude to make up for the blending.
- **Heat and time:** from `serious`, or when the GPU takes over 14 ms a frame on average, `LookGovernor` steps down: no mist, then no grain and halation, then the baked LUT. It steps back up after 60 calm seconds, and waits longer each time a return fails. Recording always wins over the look.
- While the baked LUT stands in, print light and push or pull don't show. Photos and exports still get them.

### Mist and halation

Both are made from the picture's own light, before any look, for the preview, for exports and for photos with a LUT or *Effects only* (`liveLookRim` to `withGlow` in `LiveLook.metal`, `LiveLookPasses.Glow`). Written from published descriptions and filter makers' pages, without the code of any film emulation.

**Where the light comes from.** At low ISO the camera ends about 3.2 stops above middle grey, at linear 1.65, so a lamp and a sheet of paper in the sun are nearly the same in the file. `lampLight` guesses what a lamp had above that: nothing up to 1.0, full from 1.65, then slowly more. A clipped lamp is also white in the file, so its color comes from its rim, which is bright but not clipped. Large areas count for less (`haloLight`), because a window looks as white as a lamp but is far less bright.

**Halation** is light that passes through the film, comes back from behind and exposes it again.

- *What it looks like:* [a thin orange rim right at the light that turns red further out](https://www.dehancer.com/learn/articles/halation-in-dehancer), clearest against something dark, missing at dim lights, and small on 35 mm because motion picture film has [a black backing against it](https://www.kodak.com/content/products-brochures/Film/kodak-essential-reference-guide-for-filmmakers.pdf). CineStill 800T is [the same kind of film without that backing](https://gelatinlabs.com/halation-nation-respooling-motion-picture-film-and-cinestill/), so its glow is wide and red.
- *Why these colors:* the red layer lies [furthest from the lens](https://www.analog.cafe/r/halation-in-film-photography-i3q4), so light from behind meets it first. Only strong light also reaches the green layer, and red with some green is orange. A blue or green lamp makes almost none.
- *Why this size:* light is [fully reflected at the back of the base](https://www.analog.cafe/r/halation-in-film-photography-i3q4) only at a flat angle. With 0.13 mm of base and a refraction of 1.48 (usual values for triacetate, not from a data sheet) it lands 0.24 mm away or further, half of it within about 0.45 mm. That is 1 to 2% of the width of a Super 35 frame. The rim comes from light scattered inside the layers and is much thinner.
- *The slider:* 100 is 35 mm film with its backing, mostly the rim. 200 is film without it. The wide part grows with the fourth power, so it hardly shows below 100. 100 follows a reference photo with good halation, dark shapes against a bright evening sky. In a picture 2000 pixels wide, the red there halves about every 2 pixels and is gone after 7. `rimWidth` and the strength give the same falloff at the edge of a clipped sky. 200 is set by eye.
- An evenly lit area stays as it is, and a lamp doesn't change itself. So a Log 2 export keeps its colors away from lamps and grades like the take.

**Mist** copies a black mist filter, whose particles scatter a small part of all light.

- *What it looks like:* lamps get a soft glow in their own color, and contrast falls a little, [with less lightening of shadows](https://tiffen.com/products/black-pro-mist-filter) than a white mist filter. Detail [softens slightly without losing focus](https://stillslab.com/news/diffusion-filters-decoded-what-black-pro-mist-actually-does-to-your-image).
- *How:* 12% of all light at 100 goes into a glow of six widths, each twice as wide as the one before and with a little more light (`glowShares`). Lamps add their hidden light. The widest reaches far across the picture and is the loss of contrast.
- No filter maker publishes measured numbers, so the strength is set by eye.

**Smooth and still:** each wider glow is added to the narrower one before that is blurred, so its coarse pixels never show. The largest is made from whole blocks of pixels, so small lamps don't flicker as they move. A 4K file and its smaller preview glow alike.

**Known difference:** a photo with a film simulation gets the film engine's own mist, which is a plain blur.

### The simulated anamorphic lens

This look went through four reviews and is finished. **Change it only if the owner asks.** It must not read as a horizontal bloom filter, and not as a laser either. The bend is `LiveLookMath.bent`: corners stay where they are, so no black edge shows. The flare is made at a quarter of the size:

- *Start:* `LiveLookMath.flareStrength` rises from 0.5, is still tiny at diffuse white and reaches full strength where a lamp clips. There is no threshold with a step.
- *Thin:* the light is blurred along each column until every lamp has one peak, and only the peak stays (`liveLookLensRidge`). Bright and large lamps get a slightly thicker line, and a soft layer around it that takes its light from the core. A window or a sky has no peak and makes no flare.
- *Falloff:* four rows (`flareSteps`), each wider and weaker than the one before. Bright at the lamp, a fast drop, a long weak tail.
- *One flare for a chandelier:* the two wide rows are also softened upright, so the lines of lamps close together in height melt into one. Don't look for the peak after the spread along the row: that bends lines from lamp to lamp.
- *Uneven:* slow waves in strength, color and thickness, other scales for the wide rows, two dimmer tilted lines beside it (`secondShare`), and less strength towards the corners. All of it depends on the place alone, never on chance or time, so nothing flickers.
- *No fog:* no glow around lamps. Mist is there for glow.
- *Color:* the lamp's own by default. *Flare tint* blends in the color of a coating (*Flare color*, usually blue), little near the lamp and fully far away. A clipped lamp is white in the file, so its own color comes from the light right around it.

The sides are softer than the middle (`throughEdge`, up to about 7 pixels of 1600 in the worst corner). A blur that is the same left and right and in every row looks like a filter, so it follows what lens tests show:

- *Off center:* real lenses are slightly decentered or tilted, so [one side or corner is softer than the others](https://www.lensrentals.com/blog/2016/11/fun-with-field-of-focus-ii-copy-to-copy-variation-and-lens-testing/). In [a test of anamorphic lenses](https://neiloseman.com/?p=9515), a Hawk and a Cooke were sharp on the left and blurred on the right, and two opposite corners of the Cooke were stretched more. Here the sharpest place is a little right of and above the middle. The left side and the bottom left corner are the softest.
- *Uneven:* `LiveLookMath.edgeSoftness` adds slow waves to where the softness starts and how strong it gets.
- *Shape:* sideways and upright focus differ in an anamorphic lens, so the spot is an oval, wider than high. It leans differently in each corner and has a longer tail on its outer side.
- *Fixed:* it depends on the place alone, like the flares. Every frame and every take gets the same lens.
- *Sampling:* sixteen places in a disc, evenly spaced from left to right. Fewer, or a spiral, make several copies of a thin upright line at 4K. The sharp middle takes one sample.

A chip beside the slider switches the 2.39:1 guide.

## Exports (WP-41, 60, 62, 65)

*Export* in the library or the player opens `MakeCopyScreen`.

| Kind | File | What it gets |
| --- | --- | --- |
| *Log 2, to grade*, the first choice | ProRes 422 LT, still Apple Log 2 | Only light effects: halation, mist and the anamorphic lens (`Look.log(_:)`). All start at 0 |
| *Graded video, Share* | HEVC 10-bit, 60 Mbit/s at 4K | Any look with its sliders |
| *Graded video, Master* | ProRes 422 LT | The same |

Every kind can be cropped to 4:3, 16:9, 2.39:1, 9:16 or 1:1, held still, and have its lines straightened. Size and frame rate stay those of the take, and sound is copied as it is.

- `FinishQueue` is the queue, `FinishModel` decides when it runs, `FinishWork` reads and writes one export, and `FinishRenderer` with `Finish.metal` makes its frames.
- Exports run one at a time, only while the app is in front. They pause for a take, for photos being developed, for heat and for the phone test. Leaving the app starts the running one over, because iOS stops GPU work in the background.
- An export starts only if 4 GB stay free after it. One that fails stays in the queue with its reason, *Try again* and *Remove*. If the app ends twice in the middle of the same one, it waits for *Try again*.
- **Color of graded exports:** Rec.709 primaries with a power of 1/2.2. A color that Rec.709 can't show moves towards its own grey and keeps its brightness.
- **Color of Log exports:** with nothing added every code comes out as it went in, within 3 of 1023.
- Every track is read by its own `AVAssetReader`, because the outputs of one reader wait for each other. `AVAssetReader` ends a sound track with an empty buffer without a time. `FinishSound` leaves it out and marks the sound input as finished at once, or `AVAssetWriter` holds the picture back and the export stops.
- ProRes RAW is tried once per iOS build. If iOS can't read it, RAW takes can't be exported, and the library says why.
- The Simulator can't encode ProRes, so Log and *Master* exports are only tested up to the encoder.
- *Export every take with its preview look* in Settings adds a graded export after each take, off by default.

### Hold still and straighten lines

- **Hold still** (`FinishJob.holdsStill`) is for shots from one spot. `FinishWork.measure` reads the take once. `SteadyTracker` compares every frame with one from the start, at 480 pixels of width, for shift, turn and growth, and gives moving people less weight. `SteadyPlan` then picks one place for all frames if 20% of zoom is enough, and otherwise the widest smoothing that fits into 12%.
- An export that doesn't stand still says so, and why, in the list of finished exports: too far, more than 5% of the frames couldn't be followed, or the tracker had to start anew (`SteadyPlan.problem`).
- **Straighten lines** (`FinishJob.straighten`) is set by eye and happens in the same step, so the picture is resampled only once.
- `Steady.metal` moves the file's planes before any look, so grain and vignette stay in place and Log exports hold still too. A crop leaves room to move, so 2.39:1 needs less zoom.

### Gate weave (WP-53)

A graded export moves by up to 0.12% of its width and 0.08% of its height, slower than 2 Hz, with a 0.3% zoom so no edge shows. `GateWeave` is a sum of slow sine waves, so it can't break its limits.

## Our own full-size Log (WP-50)

4224 x 3024 Log 2 without Apple's processing, in HEVC at 250 Mbit/s, about 1.9 GB a minute, or in ProRes 422 HQ. No stabilization, lens correction or noise reduction. The app calls it *experimental*.

- `OwnLogOffer` turns the results of the phone test into a yes, or a no with a reason that *Open gate, own Log* in Settings shows. It holds for one iOS build. The mode needs check 12 passed as a whole, and from check 9 the color values. ProRes also needs check 6.
- The white balance gains have to come with every live frame. Pattern, levels and color matrix may come from the RAW file that check 9 decoded, and then the mode is offered at 24 mm only.
- 25 and 30 fps are offered only if check 12 was fast enough for them in proportion.
- `OwnLogRecorder` keeps at most 3 frames in flight. The take ends when lost frames pass 1%, counted as at least 20 seconds' worth, and at `serious` heat. The file is kept.

## A look in the file (WP-51)

*Record the look into the file* in the drawer, off at every launch, one switch for each kind of video. The record button gets a film-strip ring, and the file is called `BAKED`. There is no clean copy, which the first use says.

- It works on Apple's Log 2 in `singleStream` only. RAW and own Log have no switch. Without a look the take is a clean one, and the row says that a look is missing.
- `BakedLookFrames` draws the look and `FinishPasses` turns it into Rec.709 as in a graded export.
- A take never changes its look halfway. It ends instead: when the GPU needs more than 30 ms a frame at 24 fps on average (`LookPace`), or at `serious` heat if the look would get simpler with heat. The look can't be changed meanwhile.
