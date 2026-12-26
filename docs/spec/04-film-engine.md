# Film engine

The app gets its film looks from **Vogel**, the engine inside the open source project `fotufilm-engine`. It models light hitting an emulsion, halation, dye layers affecting each other, grain, and the print, and it runs on the iPhone’s GPU for live video and for stills. That is the same chain the build plan describes. Its makers ship it in an iPhone app of their own.

I read its source, headers and build files. Nobody on this project has built or run it yet, so WP-30 has a gate and a fallback.

| Item | Value |
| --- | --- |
| Source | `https://github.com/DhaliwalX/fotufilm-engine`, folder `film-engine/` |
| Pinned commit | `04abfa62b40d0bca7f6b5e5d2aebd2305e0110e2` (Dec 25, 2026) |
| Code license | Apache-2.0. Keep `LICENSE` and `NOTICE` |
| Film profiles | 49, CC BY-SA 4.0. Credit *Fotufilm*, link https://fotufilm.com, keep the MUAStudio Inc. notice. Pictures you render carry no obligation. A changed profile file must stay CC BY-SA |
| Print and paper data | Apache-2.0 |
| Speed its authors report | 14.3 ms a 4K frame with every effect on an M4 Pro. No iPhone figure for this engine is published, so WP-30 measures it. A `realtime` switch cuts the work to a third or less |

## Build it once

`film-engine.yml` runs by hand on a cloud Mac, uploads the result as a release asset named `film-engine-04abfa62`, and nobody rebuilds it until the pin changes. Expect 10 to 20 Mac minutes.

```bash
#!/usr/bin/env bash
# scripts/build-film-engine.sh, on macOS with Xcode 27
set -euo pipefail
PIN=04abfa62b40d0bca7f6b5e5d2aebd2305e0110e2
SLANG=2026.24.2
work="$PWD/build/film-engine"; mkdir -p "$work"; cd "$work"
brew install flatbuffers
curl -fsSLO "https://github.com/shader-slang/slang/releases/download/v$SLANG/slang-$SLANG-macos-aarch64.tar.gz"
mkdir -p slang && tar -xzf "slang-$SLANG-macos-aarch64.tar.gz" -C slang
git init -q src && cd src
git fetch -q --depth 1 https://github.com/DhaliwalX/fotufilm-engine "$PIN" && git checkout -q FETCH_HEAD && cd ..
mkdir -p headers && cp src/film-engine/include/film/capi/film_capi.h headers/
printf 'module FilmEngineC {\n  header "film_capi.h"\n  link "c++"\n  export *\n}\n' > headers/module.modulemap
libraries=()
for sdk in iphoneos iphonesimulator; do     # the simulator slice lets AppTests run the engine
  SLANG_ROOT="$PWD/slang" cmake -S src/film-engine -B "out-$sdk" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 -DFILM_BUILD_TOOLS=OFF -DFILM_BUILD_TESTS=OFF
  cmake --build "out-$sdk" -j"$(sysctl -n hw.ncpu)"
  xcrun libtool -static -o "out-$sdk/libFilmEngine.a" "out-$sdk"/libFilm{CAPI,Session,Graph,Compute,Assets}.a
  libraries+=(-library "$PWD/out-$sdk/libFilmEngine.a" -headers "$PWD/headers")
  mkdir -p "Resources/shaders-$sdk" && cp "out-$sdk"/shaders/metal/*.metallib "Resources/shaders-$sdk/"
done
rm -rf FilmEngine.xcframework
xcodebuild -create-xcframework "${libraries[@]}" -output FilmEngine.xcframework
cp out-iphoneos/assets/full_catalog.ffpack Resources/
cp src/LICENSE src/NOTICE src/THIRD_PARTY_NOTICES.md src/licenses/FILM-PROFILES.txt src/licenses/CC-BY-SA-4.0.txt Resources/
rm -f film-engine.zip && zip -qry film-engine.zip FilmEngine.xcframework Resources && shasum -a 256 film-engine.zip
```

The CMake file looks for the shader compiler in SLANG\_ROOT/bin. If it still doesn’t find `slangc` through `SLANG_ROOT`, pass `-DSLANGC_EXECUTABLE=$PWD/slang/bin/slangc`. `scripts/fetch-film-engine.sh` downloads the asset with `gh release download`, checks the SHA-256 in `Vendor/FilmEngine/version.txt`, and unpacks it to `Vendor/FilmEngine/`. The app links the XCFramework, Metal and `libc++`, and copies `Resources` into the bundle as `FilmEngine/`.

**The app must also build without it.** All engine code sits behind `#if canImport(FilmEngineC)`. `project.yml` includes the framework only when `Vendor/FilmEngine/FilmEngine.xcframework` exists, through an XcodeGen include file that `fetch-film-engine.sh` writes.

## Use it for live video

Make two `ff_context_t`: `live` for the preview, and `work` for finished copies and photos, made when it is first needed. **Why two:** sessions of one context share caches that have no lock, so two threads must never be inside the same context at once. Every call returns `ff_status_t`. On anything but `FF_OK`, log `ff_last_error_message()`, read right after the failed call on the same thread because it is kept per thread, and switch the preview to its normal view.

**One lock per context, held for every engine call.** `prepareLive` waits for the lock and for the frames still in flight, then prepares. `encodeLive` may wait for another encode, but never for a prepare: while one is running or waiting in the `live` context, it throws `LookBusy`, and the preview keeps its last picture for up to 500 ms, then draws the normal view until the look is ready. Work in the `work` context never blocks the preview.

1. `ff_context_create_metal(&desc, device, queue, &context)` with `GPU.device` and `GPU.previewQueue` for `live` or `GPU.workQueue` for `work`, `compiled_shader_dir` = the bundled `FilmEngine/shaders-iphoneos`, `initial_pack_path` = the pack, `lut_cache_entries = 8`, `transient_pool_bytes = 48 MB`.
2. Off the main thread at launch, `ff_context_prewarm_pipelines` with an archive in Caches, then `ff_context_save_binary_archive`. Without this the first frame stutters.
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
| `exposure_ev`, `print_exposure_ev`, `push_pull_stops` | from `FilmSettings` |
| `grain_scale`, `halation_scale` | `grain`, `halation` |
| `gate_width_mm` | `gateWidthMM`, so grain size follows the film format |
| `export_width_px` | width of the recorded frame, which corrects grain in a smaller preview |
| `base_frame_seed` | 1, with `freeze_grain = 0` so every frame gets fresh grain |

The input is `ff_ycbcr_input_desc_t`: luma as `FF_FMT_R16_UNORM`, chroma as `FF_FMT_RG16_UNORM`, `mode = 0` (10-bit video range, BT.2020 matrix), `source_a = 1` (the Apple Log curve), `scene_scale = 1`, `input_gain = 1`, and `mat_to_rec2020` = our row-major AWG to Rec.2020 matrix. That last field is what makes it Log 2 instead of Log.

- **4:2:2 chroma:** the engine documents 4:2:0 input. Its chroma is sampled with normalized coordinates, so 4:2:2 should work. WP-30 must prove it with a color-bar frame. If it doesn’t, decode to linear Rec.2020 in our own shader first and call `ff_stream_encode_metal_command_buffer`, which takes an RGBA16F texture.
- **Mist and vignette** (`lens_bloom_strength`, `lens_vignette_cos4`) exist only in the still settings, not in the stream settings. For video, WP-40 adds them as our own two passes before the engine.

## Use it for photos and finished copies

`ff_session_still_create(context, 1024, &session)`, then `ff_still_render_external(session, &input, hash, &graph, roiOrNil, &output, &result)`.

- Input is linear Rec.2020 in RGBA16F, `color_space = 0`. Output is RGBA16F with the same display fields as above.
- `ff_graph_desc_t` takes the same names plus `lens_bloom_strength` = `mist * 0.35`, `lens_bloom_sigma_px` = 1.2% of the image width, `lens_vignette_cos4` = `vignette`, `frame_seed` = a number stored with the photo so a re-render has the same grain, and `print_or_paper_id`.
- 48 megapixels in RGBA16F is about 390 MB. Render in strips of 2,048 rows through `optional_roi`. The engine refuses an output texture that isn’t exactly as big as the strip, so use a strip-sized one (132 MB), and a shorter one for the last strip. After each strip, our own shader writes it into the finished 10-bit picture, as WP-32 describes. Pass the same `input_content_hash` for every region so the engine measures the picture once.
- Phone photos look finer than film at the same size, so start still grain at 2 times the slider value. tony’s check C settles it.
- Finished video copies use the **stream** session with `realtime = 0`, because its grain changes per frame.

## The first looks

Names on buttons are ours. Film brand names appear only on the credits screen, which says they identify the measured material and that nobody endorses the app.

| Look ID | Button | Stock | Print | Notes |
| --- | --- | --- | --- | --- |
| `film.day250.print83` | Day 250 | `vision250d` | `vision2383` | Default for video |
| `film.night500.print83` | Night 500 | `vision500t` | `vision2383` | Tungsten: shoot at 3200 K |
| `film.portrait400.print83` | Portrait 400 | `portra400` | `vision2383` | Default for photo |
| `film.gold200.print83` | Gold 200 | `gold200` | `vision2383` |  |
| `film.glow800.print83` | Glow 800 | `cinestill800t` | `vision2383` | Strong red halation |
| `film.slide50` | Vivid slide | `velvia50` | none | High contrast, clips early |
| `film.slide64` | Old slide | `kodachrome64` | none |  |
| `film.mono400` | Mono 400 | `trix400` | `vc_bw_multigrade` | Black and white |

At launch, check each ID with `ff_pack_has_stock`, `ff_pack_has_print` and `ff_pack_has_paper`. Hide a look whose parts are missing, and log it.

## Fallback without the engine

If the engine doesn’t build, doesn’t run, or costs more than 12 ms a preview frame on the phone, the app still has looks. `CubeRenderer` from WP-22 applies a 33-point LUT, and WP-40 adds bloom and grain.

`scripts/bake_looks.py` makes those LUTs on a Linux runner with `spectral_film_lut` (MIT, version 0.20.1), which simulates film from published data sheets:

1. Build a 33 x 33 x 33 grid of Log 2 codes and decode it to linear AWG, then to XYZ with our matrix.
2. Call its `film_conversion` with the negative and print film, `mode="print"`, output `Display P3` and `Gamma 2.4`.
3. Write `.cube` files with red changing fastest and the header `TITLE "<look id>"`.

The script has not been run either. Its test: middle grey (code 0.4883) must come out neutral within 0.02 and between 0.35 and 0.55, and brighter input must never give darker output along the grey axis.
