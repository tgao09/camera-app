# Film engine

The app gets its film looks from **Vogel**, the engine inside the open source project `fotufilm-engine`. It models light hitting an emulsion, halation, dye layers affecting each other, grain, and the print, and it runs on the iPhone’s GPU for live video and for stills. Its makers ship it in an iPhone app of their own.

All nine looks render on Linux with the engine’s own Vulkan backend and a software GPU, with Metal in the Simulator, and on the phone, where the first eight passed the speed limit for the live picture (bench check 14, December 26). *Soft 100* came later and hasn’t run on the phone. A gate and a fallback stay, because an iOS update or heat can change that.

| Item | Value |
| --- | --- |
| Source | `https://github.com/DhaliwalX/fotufilm-engine`, folder `film-engine/` |
| Pinned commit | `04abfa62b40d0bca7f6b5e5d2aebd2305e0110e2` (Dec 25, 2026) |
| Code license | Apache-2.0. Keep `LICENSE` and `NOTICE` |
| Film profiles | 49, CC BY-SA 4.0. Credit *Fotufilm*, link https://fotufilm.com, keep the MUAStudio Inc. notice. Pictures you render carry no obligation. A changed profile file must stay CC BY-SA |
| Print and paper data | Apache-2.0 |
| Speed its authors report | 14.3 ms a 4K frame with every effect on an M4 Pro. Bench check 14 measures it on the phone. A `realtime` switch cuts the work to a third or less |

## The build

The engine is built already: `film-engine.yml` made the release asset `film-engine-04abfa62` on a cloud Mac in 2 minutes. Nobody rebuilds it until the pin changes.

The script is `scripts/build-film-engine.sh`. It pins the engine and the Slang shader compiler, builds one slice for the phone and one for the Simulator so that AppTests can run the engine, links one call of each kind against both, and packs the XCFramework with the shaders, the film pack and the license files.

The CMake file looks for the shader compiler in SLANG\_ROOT/bin. If it still doesn’t find `slangc` through `SLANG_ROOT`, pass `-DSLANGC_EXECUTABLE=$PWD/slang/bin/slangc`. `scripts/fetch-film-engine.sh` downloads the asset with `gh release download`, checks the SHA-256 in `Vendor/FilmEngine/version.txt`, and unpacks it to `Vendor/FilmEngine/`. The app links the XCFramework, Metal and `libc++`, and copies `Resources` into the bundle as `FilmEngine/`.

**The app must also build without it.** All engine code sits behind `#if canImport(FilmEngineC)`. `project.yml` includes the framework only when `Vendor/FilmEngine/FilmEngine.xcframework` exists, through an XcodeGen include file that `fetch-film-engine.sh` writes.

## Use it for live video

Make two `ff_context_t`: `live` for the preview, and `work` for finished copies, photos and takes with the look in the file (`Quality.recording`), made when it is first needed. **Why two:** sessions of one context share caches that have no lock, so two threads must never be inside the same context at once. Every call returns `ff_status_t`. On anything but `FF_OK`, log `ff_last_error_message()`, read right after the failed call on the same thread because it is kept per thread, and switch the preview to its normal view.

**One lock per context, held for every engine call.** `prepareLive` waits for the lock and for the frames still in flight, then prepares. `encodeLive` may wait for another encode, but never for a prepare: while one is running or waiting in the `live` context, it throws `LookBusy`, and the preview keeps its last picture for up to 500 ms, then draws the normal view until the look is ready. Work in the `work` context never blocks the preview.

1. `ff_context_create_metal(&desc, device, queue, &context)` with `GPU.device` and `GPU.previewQueue` for `live` or `GPU.workQueue` for `work`, `compiled_shader_dir` = the bundled `FilmEngine/shaders-iphoneos`, `initial_pack_path` = the pack, `lut_cache_entries = 8`, `transient_pool_bytes = 48 MB`.
2. Off the main thread at launch, `ff_context_prewarm_pipelines` with an archive in Caches, then prepare a small stream for a print, a slide and a paper look, because the first call leaves out the shaders for moving pictures, then `ff_context_save_binary_archive`. Without this the first frame stutters. Never save the archive in the Simulator: Metal ends the app there with an assertion. On the phone, an attempt that never came back isn't repeated.
3. `ff_stream_desc_init_default(&s)`, then set the fields in the table below. Swift strings passed as `stock_id` and `print_id` must outlive the call, so keep them in one C-string cache.
4. `ff_stream_prepare(session, width, height, FF_FMT_RGBA16_FLOAT, &s)` when the size, stock, print, medium or push and pull changes. The engine refuses a frame whose settings differ from the prepared ones in any of these. All other sliders just change `s`. While a finger drags the push and pull slider, prepare at most every 250 ms, and once more when it lifts.
5. Per frame, `ff_stream_encode_metal_ycbcr_command_buffer(session, commandBuffer, &input, &s, &target, &result)`. It encodes into our command buffer and doesn’t commit it. Never have more than 2 frames in flight.

| `ff_stream_desc_t` field | Value |
| --- | --- |
| `medium` | `FF_MEDIUM_TRANSMISSION_PRINT` for a cinema print, `FF_MEDIUM_DIRECT_VIEW` when `printID` is nil, `FF_MEDIUM_REFLECTION_PAPER_VC` for black and white paper |
| `display_gamut`, `display_transfer` | `FF_GAMUT_DISPLAY_P3`, `FF_TRANSFER_LINEAR` |
| `print_tone_mode`, `delivery_intent` | `FF_PRINT_TONE_FIXED`, `FF_DELIVERY_SDR_BOUNDED`. Fixed, so the look never brightens or darkens by itself |
| `ring_depth`, `realtime` | 3, 1 |
| `enable_temporal_stats`, `apply_ema_auto_exposure` | 0, 0 |
| `exposure_ev`, `push_pull_stops` | from `FilmSettings` |
| `print_exposure_ev`, `print_user_trim_ev` | Print light, so that plus is always brighter. Cinema print: only `print_user_trim_ev` = `printEV`, because fixed tone ignores the other field. Slide: `print_exposure_ev` = `printEV`. Black and white paper: `print_exposure_ev` = `-printEV`, because more light makes paper darker |
| `grain_scale`, `halation_scale` | `grain`, `halation` |
| `gate_width_mm`, `gate_height_mm` | `gateWidthMM`, and that times height / width. Without the height the engine takes the film’s own, and grain and halation get the wrong size |
| `export_width_px` | width of the recorded frame, which corrects grain in a smaller preview |
| `base_frame_seed`, `freeze_grain` | `frameIndex + 1`, 1. Every frame gets fresh grain, and rendering the same frame again gives the same grain |

The input is `ff_ycbcr_input_desc_t`: luma as `FF_FMT_R16_UNORM`, chroma as `FF_FMT_RG16_UNORM`, `mode = 0` (10-bit video range, BT.2020 matrix), `source_a = 1` (the Apple Log curve), `scene_scale = 1`, `input_gain = 1`, and `mat_to_rec2020` = our row-major AWG to Rec.2020 matrix. That last field is what makes it Log 2 instead of Log. `chroma_offset_x` = 0.5 / luma width, because chroma sits on the left one of its two pixels.

**Output textures need the usage `.renderTarget`**, live and for stills, because the engine draws into them.

- **4:2:2 chroma:** the engine documents 4:2:0 input. 4:2:2 works as well: color bars match our own decode within 0.01, and their edges within 2 pixels. Frames in any other format are decoded to linear Rec.2020 in our own shader first and go through `ff_stream_encode_metal_command_buffer`, which takes an RGBA16F texture.
- **Mist and vignette** (`lens_bloom_strength`, `lens_vignette_cos4`) exist only in the still settings, not in the stream settings. For video, `LiveLookPipeline` adds them as our own passes before the engine.

## Use it for photos and finished copies

`ff_session_still_create(context, 1024, &session)`, then `ff_still_render_external(session, &input, hash, &graph, roiOrNil, &output, &result)`.

- Input is linear Rec.2020 in RGBA16F, `color_space = 0`. Output is RGBA16F with the same display fields as above.
- `ff_graph_desc_t` takes the same names plus `lens_bloom_strength` = `mist * 0.35`, `lens_bloom_sigma_px` = 1.2% of the image width, `lens_vignette_cos4` = `vignette`, `frame_seed` = a number stored with the photo so a re-render has the same grain, and `print_or_paper_id`.
- 48 megapixels in RGBA16F is about 390 MB. Render in strips of 2,048 rows through `optional_roi`. The engine refuses an output texture that isn’t exactly as big as the strip, so use a strip-sized one (132 MB), and a shorter one for the last strip. After each strip, our own shader writes it into the finished 10-bit picture. Pass 0 as `input_content_hash`. With fixed tone the engine measures nothing in the picture, so a shared hash saves no time, and a reused texture could show an older photo. Strips came out identical to the whole picture.
- Phone photos look finer than film at the same size, so still grain is 2 times the slider value. `FilmEngineRenderer` does that itself (`FilmSettings.stillGrain`).
- Finished video copies use the **stream** session with `realtime = 0`, because its grain changes per frame.

## The looks

`looks.json` holds them. Every look starts with grain at 25 of 100, halation at 100, and everything else at 0. They stand beside *Effects only*, a neutral LUT of our own without film.

Names on buttons are ours. Film brand names appear only on the credits screen, which says they identify the measured material and that nobody endorses the app.

| Look ID | Button | Stock | Print | Notes |
| --- | --- | --- | --- | --- |
| `film.day250.print83` | Day 250 | `vision250d` | `vision2383` | The usual one for daylight |
| `film.night500.print83` | Night 500 | `vision500t` | `vision2383` | Tungsten: shoot at 3200 K |
| `film.portrait400.print83` | Portrait 400 | `portra400` | `vision2383` |  |
| `film.soft100.print83` | Soft 100 | `reala100` | `vision2383` | Muted color, open shadows, soft detail, see below |
| `film.gold200.print83` | Gold 200 | `gold200` | `vision2383` |  |
| `film.glow800.print83` | Glow 800 | `cinestill800t` | `vision2383` | Strong red halation |
| `film.slide50` | Vivid slide | `velvia50` | none | High contrast, clips early |
| `film.slide64` | Old slide | `kodachrome64` | none |  |
| `film.mono400` | Mono 400 | `trix400` | `vc_bw_multigrade` | Black and white |

**Soft 100** is for the muted, soft kind of film picture. Its film settings carry a `FilmTone`, which the other looks don’t have and no slider shows. A saved copy keeps it.

| `FilmTone` | Value | Engine field |
| --- | --- | --- |
| `saturation` | 0.5 of the light’s color | `scene_saturation_offset` = -0.5 |
| `shadows` | 0.35 | `scene_shadows` |
| `softness` | 3 times the print’s own blur | `output_softness_scale` |
| `grainColour` | 0.3 | `grain_colour_scale` |

- The base was chosen by measuring 23 color films of the pack on one twilight photo. `reala100` turned a violet blue sky furthest towards cyan and kept blue in the shadows.
- The look doesn’t darken: middle grey stays where the other looks have it.
- **Saturation in the live picture:** `scene_saturation_offset` switches the engine’s fast tables off. So for live pictures and video `LiveLookPipeline` decodes the frame itself, as it does for mist, and `liveLookDecode` takes the color out. It clips negative light first and then uses the weights of BT.2020, in the same order as the engine does for photos. The other way round, strong blue and magenta come out different. `FilmEngineRenderer` refuses camera planes for such a look with `needsLinearInput`.

At launch, check each ID with `ff_pack_has_stock`, `ff_pack_has_print` and `ff_pack_has_paper`. Show the baked LUT instead of a look whose parts are missing, and log it. `FilmEngine.usable(_:)` does both, and also in a build without the engine.

## Fallback without the engine

If the engine doesn’t build, doesn’t run, or costs more than 12 ms a preview frame on the phone, the app still has looks. `CubeRenderer` applies a 33-point LUT, and `LiveLookPipeline` adds glow and grain.

`scripts/bake-looks.sh` makes those LUTs on Linux with the film engine itself, so a LUT has the same colors as the look it stands in for. The results are in `App/Resources/LUTs/<look id>.cube`:

1. `scripts/bake_looks.cpp` draws a 33 x 33 x 33 grid of Log 2 codes, one pixel each, with grain, halation and blur off and a huge film format, and stops if a pixel depends on its neighbors.
2. The output is Rec.709 with gamma 2.4, which is how `CubeRenderer` reads a LUT. Colors outside Rec.709 are clipped, so the LUT is a little less vivid than the engine.
3. Red changes fastest, and the header is `TITLE "<look id>"`.

`FilmEngine.bakedLUT(for:)` gives the LUT version of a look, with its exposure, grain, halation, mist and vignette in `effects`. Print light and push or pull are lost. It finds the LUT by film and print, so a saved look has one too. `CamCore` has a test for all nine: middle grey (code 0.4883) neutral within 0.03, *Old slide* 0.05, between 0.35 and 0.55, and never darker for brighter input along the grey axis.
