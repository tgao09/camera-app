# Status

As of December 30, 2026. This file says where the app stands. How the parts work is in `docs/spec/`.

## In short

- Every planned part is built and on `main`: video, photos, looks, exports, library and the phone test.
- The newest install file is `ProCam-35`, from [app build 35](https://github.com/tgao09/camera-app/actions/runs/52776002572). GitHub deletes it on January 13. Its 258 Simulator tests passed. It holds everything on `main` up to pull request 45.
- GitHub runs jobs again since the repository became public on December 30. Mac and Linux builds are free and unlimited as long as it stays public.
- The phone test ran once, on build 15. Its failures have fixes, and most of those are guesses until the test runs again.

## New in build 35

Compiled and tested in the Simulator, not yet tried on the phone.

| Pull request | What |
| --- | --- |
| 40 | Finished exports stay in a list that says where they are |
| 41 | An export that couldn't hold still says so, and why |
| 42 | HEVC Log 2 takes the 4:2:2 camera format. ProRes RAW gets a second try inside the phone, in ordinary space. The phone test can repeat only the checks that didn't pass. `Broadcaster` no longer locks up when a listener ends while a value is sent |
| 44 | *Master* exports are 422 LT. Halation starts at 0 in a *Log 2* export. The code for real anamorphic lenses is gone |
| 45 | The histogram stands beside the lens rail, the false color legend to its right |

## Merged after build 35

Not compiled on a Mac yet.

- Halation and mist are new. Halation now also works at low ISO, is orange at the lamp and red further out, and goes from 35 mm film at 100 to film without its backing at 200. Mist glows in the lamp's color and lowers contrast a little.
- The soft sides of the anamorphic look are uneven: one side and one corner are softer, as in a real lens.
- **Liquid Glass (WP-21):** the main screen, the drawer and Settings follow Apple's Camera now, with a layout for the phone upright and one for its side. The histogram left the picture. Compiled in build 39 and checked on screenshots from the Simulator, not yet on the phone.
- The camera works with the phone upright, for photos and videos. The screen turns by gravity, also while the rotation lock is on.

## What the phone test said

Build 15, December 26, iPhone 18 Pro with iOS 27.3. Of the 16 entries in the report, 11 passed.

| Check | Failed because | State of the fix |
| --- | --- | --- |
| 6. ProRes Log 2 | A time scale of 600 rounded the frame times | In build 33, unproven |
| 7. ProRes, fallback | The limit was too strict for Apple's own recorder | In build 33, unproven |
| 8. HEVC Log 2 | The phone offers Log 2 only in 4:2:2 formats, and the app asked for 4:2:0 | In build 35, unproven. Build 33 still fails here |
| 9. Open gate | iOS refused ProRes RAW inside the phone: *supported only on external storage device* | In build 35, unproven. Build 33 has only the first tries |
| 13. Photos | 12 MP RAW wasn't listed beside ProRAW, and 48 MP sizes were read wrongly | In build 33, unproven |

Proven by that test:

- An app signed with a free Apple ID can use Pro Video Storage.
- One session records ProRes and feeds the live picture, without dropped frames.
- Our own full-size Log keeps 24 fps (check 12). The app still hides the mode until check 9 has given it the color values of the RAW frames.
- The film engine is fast enough for the live picture.
- Iris, shutter and ISO by hand all together are accepted. ISO alone and iris with ISO are refused, so the app sets the missing value by hand as well.
- The phone stayed cool.
- Apple's own Log 2 in open gate ends at 1920 x 1440.

## Next

1. Get GitHub to start jobs again, then one Mac build with `both`.
2. Install it and repeat checks 6, 7, 8, 9 and 13. Read the report with `scripts/read_report.py`.
3. Build nothing more for ProRes RAW inside the phone before that report.

## Only the phone can tell

1. Whether ProRes RAW records inside the phone, and in which way (`rawWay` in check 9).
2. A *Log 2* export with halation in DaVinci Resolve: the same color as the take with all sliders at 0, an orange to red glow around lamps with halation up. Also whether halation at 100 and mist at 25 to 50 look right on real lamps: they were tuned on a drawn night scene.
3. *Hold still* on a 20-second handheld shot at 24 and 100 mm: does it stand like on a tripod, how long does the first reading take, how much does it crop?
4. *Straighten lines* on a wall at 13 mm: which value makes it straight?
5. Stabilization: do the screen's edges match the file at 13, 24 and 100 mm, is the sound in step, how long does a take need to start and stop? The log line `stabilization` names the modes iOS really ran.
6. The library with real 48 MP photos: speed, memory, swiping, selecting many.
7. ProRAW and 12 MP RAW of one scene: equal brightness within 0.3 stops. `bayerOffsetEV` from check 13 goes into `DevelopRAW.offsetEV`.
8. Highlights of ProRAW: whether the light above white is real. See **Develop the photo** in `docs/spec/09-looks-photos-exports.md`, and `file`, `tones` and `limitedTones` in check 13.
9. The photo preview, which is Apple's finished 8-bit picture with the look on top, beside the developed RAW.
10. Grain at 25 and the anamorphic slider, in the preview and in exports.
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
