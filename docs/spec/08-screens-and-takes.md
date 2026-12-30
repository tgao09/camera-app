# Screens, takes and library

What the person sees and what happens to their files. The words on screen are defined in the overview.

## The look of the app

Modelled on Apple's Camera: the picture first, few controls, all of them Liquid Glass. The parts are in `App/UI/Main/MainStyle.swift`.

| Use | For |
| --- | --- |
| `glassBacking(in:)` | A group of controls: lenses, the five values, Video and Photo |
| `glassButton(in:)`, `GlassIconButton` | A single button. It answers to the finger |
| `glassPanel(radius:)` | The drawer, cards, banners and the look editor. Tinted dark, so that text stays legible over a bright picture |
| `selection(_:in:)` | The active choice inside a glass |

- **Never glass on glass**, and no glass for what is only read, such as the histogram and small labels. [Apple's guide](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass) asks for both.
- Yellow is the only accent: what is active, on or set by hand. Red means recording, clipping or no time left.
- Sheets, forms, menus and toolbars are Apple's own, without backgrounds of ours. `narrowForm()` keeps their lines together in landscape.
- iOS makes glass solid by itself when *Reduce Transparency* is on.

## Main screen (WP-21)

The screen turns with the phone, also while iOS's rotation lock is on. It stays as it is during a take, and the calibration and the phone test are always sideways. `MainLayout` in `CamCore` places everything, for the phone upright and on its side, and Linux tests prove that nothing overlaps. Nothing that takes touches goes under the Dynamic Island or into the bottom 21 points.

| What | Upright | On its side |
| --- | --- | --- |
| Picture | As wide as the screen, from under the island. 3:4 is centered in the place of 9:16 | Centered, as large as fits |
| Pill with the format, such as `4K 24 Log 2 LT`. During a take the timecode on red takes its place. The time left joins it from 2 minutes down. A tap changes the format | Top center | Top center |
| Small labels, or one banner in their place | Under the pill | Under the pill |
| Record button or shutter | Bottom center | Right, in the middle |
| Lenses: 13, 24, 48, 100, 200. During a take only those that can be used | Above the shutter | Left of the shutter |
| Video and Photo | Under the shutter | Above the shutter |
| Looks button, yellow while a look is active | Right of the shutter | Under the shutter |
| Library, in Photo the last photo | Bottom left | Bottom right |
| Button for the drawer | Bottom right | Top right |
| Eye that hides the controls | Left, in line with the looks button | Top, above the lenses |
| A small pill that says *Auto*, or the values set by hand. A tap opens all five, with the dial above them while a value owns it. The bar of looks and the look editor open in their place | Above the lenses | Bottom center |
| Histogram | Left of the island, above the picture | In the black bar, lower left |
| False color legend | Left, under the labels | The same |

- **The histogram never covers the picture**, in 16:9 and in 4:3. It is small and has no words: the white line is middle grey, the red one the clip point. In Photo the line is orange, because only the preview ends there and the RAW file keeps more. Only a screen without room beside the picture gets it on the picture.
- **Hidden controls:** the eye takes everything away except the picture with its zebras, false color, look and framing guides, the record button, and what keeps a shot from being ruined: the timecode, the time left once it is short, dropped frames, heat, *Recorded look*, banners, and the reason why recording is blocked. The eye stays as a faint sign in the same place and brings the controls back. Focus by tap, the volume buttons and Camera Control still work. A new start of the app shows the controls. Moment's Pro Camera II does the same with its Zen Mode, and Blackmagic Camera with a swipe up or down. A swipe is not used here, because nothing on the screen would show the way back.
- Video, Photo and the library go away during a take, which locks them anyway.
- A label counts dropped frames during a take.
- A banner leaves after 6 seconds unless it needs a tap.
- *Recorded look* stays on the screen as a label while a look goes into the file, because that take has no clean copy.
- **Drawer:** four round switches on top for Zebras, Histogram, False color and Grid with its level. Under them Format, Record to, Stabilization, Aspect ratio guides, Record the look into the file, Calibrate zebras with how far the stripes can be trusted, Exports while there are any, and Settings.
- **Focus:** tap the picture to focus there. The slider beside the yellow box changes the brightness from -3 to 3 stops while anything is on auto, and a double tap sets it to 0. A long press focuses once and then holds the lens position. While the looks are open and one is active, a hold compares with the normal view instead.
- **Record button:** disabled with a reason while the gate blocks, a spinner while a take is finishing. The volume buttons do the same. Under a sheet they only stop a running take.
- Recording format, lenses, mode switch, library and place are locked during a take, apart from 24 to 48 and 100 to 200 mm.
- Recording formats, library and settings are sheets. A banner would be under a sheet, so sheets show their problems themselves.
- The camera can also be without permission, starting, interrupted, too hot, stopped with *Try again*, or on an unsupported phone, which means that it has no `capabilities` at all.
- Settings holds what is rare, in four groups: *Start with*, *Recording*, *Automatic exports* and *Help*. The details of an automatic export show only while it is on.
- Digits are monospaced, text is at least 13 points, touch targets are at least 44 points.

## Dial (WP-20)

- Iris, shutter, ISO, focus and white balance in one row, open until the arrow at its end is tapped. On auto a value is white with an `A`, by hand it is yellow. Tap gives it the dial, double-tap switches between auto and manual.
- `TickDial` moves one entry per 9 points. Two fingers make it four times slower, until both have left. At most 30 requests a second go to the camera, plus always the last one.
- The dial shows the dialled value until the camera confirms it, for at most a second. After a refusal it goes back.
- When the camera changes a request, the changed values flash once, and a line says what happened.
- A long press switches the shutter between angle and time. Angle is the default in Video, time in Photo.
- White balance has quick stops at 3200, 4300, 5600 and 6500 K and *Lock*, which holds the current auto value. Tint is behind a second tap.
- A control that can't move explains itself on tap, such as the fixed iris of a lens.
- Movement and wording are in `CamCore/Controls`, with Linux tests.

## Camera Control button (WP-26)

- The phone's side button offers lens, iris, shutter, ISO, focus and looks, as far as `maxControlsCount` allows. Its actions go through the same models as the screen.
- It has no entry for auto. On auto it stands where the camera is, and turning it makes the value manual.
- While Apple's overlay is showing, which `sessionControlsWillEnterFullscreenAppearance` says, our own dial hides.
- A full press starts or stops a take or takes a photo.

## LUTs (WP-22)

- `.cube` files come in through the file picker of the Film Fridge, *Open in ProCam*, or `Documents/LUTs/`, which is read at launch and on return to the app. Files there are never changed or deleted.
- The app asks what a LUT expects: Apple Log 2, Apple Log or Rec.709, with a guess from its name. The answer can be changed later.
- `CubeFile` reads 3D tables from 2 to 65 points and refuses broken files with a clear message, also unknown header entries, which may change what the numbers mean.
- A picked or opened LUT is applied at once. One found in `Documents/LUTs/` waits in the Film Fridge, because whole packs come that way.
- `CubeLook.apply` in `CamCore` is the reference for the step from frame to screen. The shader interpolates tetrahedrally and matches it within 1/1023.
  - A Log 2 LUT gets the frame's codes as they are. An Apple Log LUT gets them after a change of primaries to Rec.2020. A Rec.709 LUT gets the normal view's shoulder and a power of 1/2.4.
  - The LUT's output is read as Rec.709 with gamma 2.4. *Strength* mixes it with the normal view in linear light.
- The active look is remembered for video and photo separately. The bar begins with *No look*.

## Film Fridge (WP-22)

The bar of looks shows only the ones the person added, in their order. All looks are in the *Film Fridge*, named after the place where photographers keep their film.

- The bar is the same in the camera, under photos and videos in the library, in the export screen and on the Camera Control button. The export screen always offers *Effects only* as well.
- The refrigerator button beside the bar opens the fridge. *In your bar* comes first and is sorted by dragging, the others follow by kind. Plus adds, minus takes out. Nothing is deleted there.
- A tap on a look uses it at once and closes the fridge, without adding it. A look that is on but not in the bar stands in front of it for as long as it is on, so the bar never hides what is active.
- Looks the person imports or saves go into the bar by themselves, a saved one right behind its origin.
- `AppSettings.lookBar` keeps the IDs. An ID without a look keeps its place, because film looks appear only when the engine has answered. At the first launch the bar gets what was in use: the active looks, those with moved sliders, saved looks and imported LUTs.
- Each look has a swatch: `LookSwatch` in `CamCore` sends six colors, from 2 stops above to 3 below, through its LUT, and `LookSwatches` keeps the pictures. Film looks use their baked LUT, so grain and halation don't show.
- **Why a list with swatches:** Lightroom hides and shows presets on a separate page too, but only whole groups. A live picture behind the page isn't possible sideways, where iOS makes every sheet as high as the screen.
- `List` with `onMove` does the sorting. The `reorderContainer` of iOS 27 is for grids and stacks, which this isn't.

## Zebras and calibration (WP-23)

- *Calibrate zebras* in the drawer measures one lens at a time with a bright lamp, following *Calibration* in **Colour and clipping**. It restores the mode and exposure afterwards.
- The result shows the measured points, the fitted curve, the error and any notes, and counts only after *Use it*.
- `calibration.json` keeps every measured point and the iOS build, and the app warns when iOS has changed since.
- The label on the picture says when the stripes rest on the built-in default (*uncalibrated*) or on RAW preview frames (*estimated*).

## Recording formats and guides (WP-24, 60, 64)

- The sheet *Recording format* lists what this lens and phone really offer, with frame rates, codec, gigabytes a minute and the time left. A ProRes codec chosen there for Apple's Log is remembered.
- Choosing RAW the first time explains that it needs an editor that reads ProRes RAW, has no stabilization, and has no 48 and 200 mm.
- *Aspect ratio guides* are 4:3, 16:9, 2.39:1, 9:16 and 1:1. Two can be on. What is outside both is dimmed by 45%. The first one goes into the sidecar. The file always keeps the full picture. A guide belongs to the sensor and turns with the phone, so on an upright picture 16:9 is called 9:16 and 2.39:1 is called 1:2.39. Exports of upright takes and photos use those names too.
- The guides work in photo mode too, except in *48 HEIF*, which can't be cropped later. There the crop lies along the photo's long side.
- *Stabilization* is Off, Standard or Strong, for Apple's Log only. **iOS camera rules** has the details.

## Takes (WP-25)

- `TakesModel` decides when, `TakeCoordinator` starts and stops, and `TakeStore` does everything on the disk.
- The time left updates every second, amber under 2 minutes, red under 30 seconds. When recording is blocked, the screen says why and offers up to two ways out, such as *Refill now*, *Open Settings* or *Record HEVC*, which takes the same shape and frame rate if the lens has it, otherwise the nearest.
- Pro Video Storage is refilled after each take. The next take waits up to 5 seconds for it, then *Preparing storage* appears.
- A take that gets no picture within 8 seconds is stopped.
- **After a crash**, the app opens every take without a proper end at the next launch. One with at least a second of picture is kept as *recovered*, others are marked as an error, and the files stay.
- The app never deletes or overwrites a file on its own decision. A take that couldn't start leaves its small sidecar.
- *Rename* adds words after the fixed part: `A003_1530_24mm_LOG2 beach.mov`. Sidecar and exports are found by the number, so they keep their names.

## Library (WP-61, 65)

- `LibraryScreen` shows photos and takes together by day, newest first, with a filter *All*, *Photos*, *Videos*, multiple selection for sharing and deleting, and the space used and left. It lists the newest 2,000 photos.
- **Photos** open in `PhotoViewer`: a tap hides everything but the picture, a swipe goes on, `LookTray` puts the bar of looks and the sliders under it.
- **Takes** open in `TakePlayerScreen`, which plays Log through the take's look, with the same `LookTray`. A look changed there is kept in the sidecar and used by the next graded export. The recorded file never changes. RAW takes and exports play in Apple's player.
- *Export* opens the export screen, see **Looks, photos and exports**.
- *Delete* removes the original, its details and its exports. *Delete, but keep exported videos* frees only the large file.
- **Finished exports** stand on top of the library with their place in the Files app, *Play*, *Share* and *Save to Photos*, until they are taken off the list or their file is gone. The last ten are kept. An export lies beside its take and never goes into Photos by itself.
- *Save to Photos* asks only for the right to add. A refusal is shown at the export, with the way to Settings.

## Drives and high frame rates (WP-52)

- The drawer row *Record to* offers *Phone, fast space*, *Phone* and *SSD*. Inside the phone the codec decides, because iOS takes only ProRes into the fast space. So *Phone* switches to HEVC and *Phone, fast space* to ProRes. *SSD* takes both.
- iOS asks for permission when *SSD* is chosen for the first time.
- If the drive is away, takes go to the phone, and to the drive again when it is back.
- 60, 100 and 120 fps in 422 LT and RAW are offered only while takes go to the drive.
- iOS names the files on a drive itself. The sidecar stays on the phone and holds the drive's name, the file's place and a bookmark. The library lists such a take and says where its file is, but can't play, rename, share or export it. *Delete* removes only the entry.
- **Unplugged during a take:** the take ends with `TakeResult.driveLost`. When a drive comes, the app looks for the file of every take without a proper end and marks it *recovered* if it has at least one second. Takes on a drive are written in 10-second fragments, so at most that much is lost.
- A file is looked for by its bookmark. Its plain path counts only on the drive with the same ID, because every drive has a `DCIM/100APPLE/IMG_0001.MOV`.
- Closing a file on a drive may take 20 seconds. After that the take ends as failed.
