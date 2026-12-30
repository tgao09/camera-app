# Status

As of December 30, 2026. This file says where the app stands. How the parts work is in `docs/spec/`.

## In short

- Every planned part is built and on `main`: video, photos, looks, exports, library and the phone test.
- The newest install file is `ProCam-35`, from [app build 35](https://github.com/tgao09/camera-app/actions/runs/52776002572). GitHub deletes it on January 13. Its 258 Simulator tests passed. It holds everything on `main` up to pull request 45.
- GitHub runs jobs again since the repository became public on December 30. Mac and Linux builds are free and unlimited as long as it stays public.
- The phone test ran again on December 30, on build 35 with iOS 27.4: 14 of 15 checks passed. Only 12 MP RAW photos failed.

## New in build 35

| Pull request | What |
| --- | --- |
| 40 | Finished exports stay in a list that says where they are |
| 41 | An export that couldn't hold still says so, and why |
| 42 | HEVC Log 2 takes the 4:2:2 camera format. ProRes RAW gets a second try inside the phone, in ordinary space. The phone test can repeat only the checks that didn't pass. `Broadcaster` no longer locks up when a listener ends while a value is sent |
| 44 | *Master* exports are 422 LT. Halation starts at 0 in a *Log 2* export. The code for real anamorphic lenses is gone |
| 45 | The histogram stands beside the lens rail, the false color legend to its right |

## Merged after build 35

Passed all 259 Simulator tests in build 46, which made no install file.

- Halation and mist are new. Halation now also works at low ISO, is orange at the lamp and red further out, and goes from 35 mm film at 100 to film without its backing at 200. Mist glows in the lamp's color and lowers contrast a little.
- The soft sides of the anamorphic look are uneven: one side and one corner are softer, as in a real lens.
- The bars of looks show only the looks that were added. All others wait in the *Film Fridge*, with a color swatch each.
- **Liquid Glass (WP-21):** the main screen, the drawer and Settings follow Apple's Camera now, with a layout for the phone upright and one for its side. The histogram left the picture. Compiled in build 39 and checked on screenshots from the Simulator, not yet on the phone.
- **Hidden controls (WP-21):** an eye clears the picture down to the zebras, the record button, the timecode and warnings. The values fold into one small pill until they are needed. Checked on the screenshots of build 54, not yet on the phone.
- The camera works with the phone upright, for photos and videos (pull request 50). The screen turns by gravity, also while the rotation lock is on. Not part of build 46: it compiled in build 44, where one screenshot test was too impatient. The fix for that hasn't run on a Mac yet.

## What the phone test said

Build 35, December 30, iPhone 18 Pro with iOS 27.4. Checks 6 to 9, which failed on build 15, pass now.

| Finding | State |
| --- | --- |
| **12 MP RAW photos** (check 13): iOS lists only ProRAW, on all three lenses, in every setup and format of our session | Open. The next build also asks plain sessions with the `.photo` preset, to see whether our session is in the way |
| **ProRes RAW records inside the phone**, 238 frames in 10 seconds, none dropped, and the file can be read back | Works. It went to ordinary space, because the first frames said that white balance wasn't locked yet. The app now waits longer, so the next test tells whether the reserved space takes RAW too |
| **The reserved space is never refilled:** `replenishCapacity` fails with -17210 at once, 30.8 of 50 GB left | Open, only a note. Apple documents no such code |
| The clip point is the same at f/4 and f/1.48, less than 1 code apart | The calibration no longer closes the iris, whose blades can be heard and felt |
| A film look could stay off after the app was left, because iOS stops all drawing in the background | Fixed, not yet in a build tried on the phone |

Proven by the two tests:

- An app signed with a free Apple ID can use Pro Video Storage.
- One session records ProRes and feeds the live picture, without dropped frames.
- Our own full-size Log keeps 24 fps (check 12). Check 9 found the color values in the RAW frames, so the app offers the mode.
- The film engine is fast enough for the live picture.
- Iris, shutter and ISO by hand all together are accepted. ISO alone and iris with ISO are refused, so the app sets the missing value by hand as well.
- The phone stayed cool.
- Apple's own Log 2 in open gate ends at 1920 x 1440.

## Next

1. Repeat check 13 on a build newer than 35. If a line `rawTypes.fresh …` in the report names a type other than `l64r`, set the 12 RAW session up that way. If none does, iOS doesn't give plain RAW photos on this phone: hide the mode, or take the picture from a ProRes RAW frame if the owner asks.

## Only the phone can tell

1. How long ProRes RAW records inside the phone without dropping frames. The test ran 10 seconds. And whether the file opens in DaVinci Resolve.
2. A *Log 2* export with halation in DaVinci Resolve: the same color as the take with all sliders at 0, an orange to red glow around lamps with halation up. Also whether halation at 100 and mist at 25 to 50 look right on real lamps: 100 was matched to a photo with a bright sky, the rest was tuned on a drawn night scene.
3. *Hold still* on a 20-second handheld shot at 24 and 100 mm: does it stand like on a tripod, how long does the first reading take, how much does it crop?
4. *Straighten lines* on a wall at 13 mm: which value makes it straight?
5. Stabilization: do the screen's edges match the file at 13, 24 and 100 mm, is the sound in step, how long does a take need to start and stop? The log line `stabilization` names the modes iOS really ran.
6. The library with real 48 MP photos: speed, memory, swiping, selecting many.
7. ProRAW and 12 MP RAW of one scene: equal brightness within 0.3 stops. `bayerOffsetEV` from check 13 goes into `DevelopRAW.offsetEV`.
8. Highlights of a look on ProRAW: natural since `extendedDynamicRangeAmount` is 0? Whether they bend softly near white is open, see **Develop the photo** in `docs/spec/09-looks-photos-exports.md`, and `tones` and `stretchedTones` in check 13. Also whether halation and mist still show around lamps on photos: a clipped lamp is now 1.3 to 1.6 times white, so their glow is weaker than before.
9. The photo preview, which is Apple's finished 8-bit picture with the look on top, beside the developed RAW.
10. *Soft 100*, the newest film look: does it look soft and muted on real photos, and does the live picture stay smooth? Check 14 doesn’t time it. Grain at 25 and the anamorphic slider, in the preview and in exports.
11. Exports of every kind: *Log 2*, *Share*, *Master*.
12. A LUT and a film look recorded into the file for 2 minutes at 24 fps, and heat in general.
13. A drive: the permission question, a pulled cable, 4K at 120 fps. Nobody has tested one.
14. Liquid Glass over the live picture: legible in front of a bright sky, and no dropped frames or extra heat in a 2-minute ProRes take.
15. The histogram clear of the island and the round corner, whichever way the phone is held.
16. Holding the phone upright: does the screen turn with the rotation lock on and off, does a tap focus where it landed, is the file upright in Photos, on Windows and in DaVinci Resolve?

## Known limits

- No wide video while the phone is upright. The owner decided against it, see *Upright and sideways* in the camera rules.
- The simulated anamorphic lens turns with the phone, as a real one does: its streaks run up and down in an upright take.
- *48 HEIF* photos get no look and no crop.
- Takes on a drive can't be played or exported in the app.
- The library lists the newest 2,000 photos. Older ones are in the Files app.
- *Straighten lines* is one slider set by eye, for video exports. ProRAW at 24 mm gets no lens correction from the app, because Apple's decoder doesn't support it there. 13 and 100 mm weren't asked. Whether iOS corrects ProRAW before it writes the file is unknown.
- The anamorphic look and gate weave exist for video only.
- ProRes above 30 fps needs a drive and is offered in 422 LT and RAW, not in HQ.

## Decisions that stand

- The recorded take is never changed. A look chosen later is kept beside it.
- Looks are for the preview unless *Record the look into the file* is on.
- Exports are started by hand. The switches for automatic ones exist and are off.
- Halation for grading goes into a *Log 2* export, not into the recording.
- Stabilization while recording is Apple's own, off by default, and never on for RAW, photos, the phone test or the calibration. **No stabilizer of our own for recording.**
- For a tripod look: record with stabilization off, then export with *Hold still*. Both together crop twice.
- The simulated anamorphic look is finished. Change it only if the owner asks.
- 48 MP ProRAW is the default photo. A RAW decoder of our own would help only 12 MP RAW, needs a real 12 MP DNG first, and starts only if the owner asks.
- New fields in saved files must be optional. Only `AppSettings` fills gaps by itself.
