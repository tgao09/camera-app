# Colour and clipping

All of this maths is tested Swift in `CamCore/Colour` and `CamCore/Video`. The Metal shaders must give the same numbers. Where a shader and the Swift version disagree by more than one 10-bit code, the shader is wrong.

## The Apple Log curve

Apple Log and Apple Log 2 use the same curve. Only the primaries differ. Linear 1.0 is 100% reflectance, so middle grey is 0.18 and code 1.0 means linear 12.

```text
R0 = -0.05641088   Rt = 0.01   c = 47.28711236
beta = 0.00964052  gamma = 0.08550479  delta = 0.69336945
Pt = c * (Rt - R0)^2 = 0.2085553

encode(x):  x < R0 -> 0;   x < Rt -> c * (x - R0)^2;   else gamma * log2(x + beta) + delta
decode(p):  p < 0  -> R0;  p < Pt -> sqrt(p / c) + R0;  else 2^((p - delta) / gamma) - beta
```

Code 0 to 1 is 10-bit video range, 64 to 940.

| Linear | Stops from grey | Code | 10-bit |
| --- | --- | --- | --- |
| 0 | black | 0.1504765 | 196 |
| 0.01 | -4.2 | 0.2085553 | 247 |
| 0.18 | 0 | 0.4882725 | 492 |
| 0.36 | +1 | 0.5706 | 564 |
| 0.9 | +2.3 | 0.6816868 | 661 |
| 1.0 | +2.5 | 0.6945530 | 672 |
| 4.0 | +4.5 | 0.8646760 | 821 |
| 12.0 | +6.1 | 1.0 | 940 |

The constants come from OpenColorIO’s Apple camera transforms and reproduce the values in Apple’s own Log white paper.

## From frame to RGB

Log 2 frames are YCbCr with the BT.2020 matrix, 10-bit video range, whatever their primaries:

```text
y = (Y - 64) / 876    u = (Cb - 512) / 896    v = (Cr - 512) / 896
R' = y + 1.4746 v     G' = y - 0.164553 u - 0.571353 v     B' = y + 1.8814 u
```

In Metal, bind plane 0 as `r16Unorm` and plane 1 as `rg16Unorm`. Apple stores 10 bits in the high bits, so `Y = sample * 65535 / 64`. R’, G’ and B’ are Log codes. Decode each one, then apply a matrix.

### Matrices

Row-major, for linear light, all with a D65 white. AWG is Apple Wide Gamut, the primaries of Log 2: R (0.725, 0.301), G (0.221, 0.814), B (0.068, -0.076). `CamCore` holds the inverses too.

| Matrix | Row 1 | Row 2 | Row 3 |
| --- | --- | --- | --- |
| AWG to XYZ | 0.6514915, 0.2215531, 0.0774113 | 0.2704813, 0.8160373, -0.0865185 | -0.0233638, -0.0350876, 1.1475092 |
| XYZ to AWG | 1.7268435, -0.4753860, -0.1523360 | -0.5704962, 1.3864728, 0.1430215 | 0.0177152, 0.0327153, 0.8727243 |
| AWG to Rec.2020 | 1.0281009, 0.0989788, -0.1270798 | 0.0025203, 1.1708496, -0.1733700 | -0.0220876, -0.0640504, 1.0861380 |
| AWG to Display P3 | 1.3819790, -0.1934716, -0.1885074 | -0.0641893, 1.2537948, -0.1896054 | -0.0196064, -0.0877925, 1.1073990 |
| AWG to Rec.709 | 1.7072804, -0.5190199, -0.1882605 | -0.1250107, 1.3146624, -0.1896516 | -0.0436243, -0.1912144, 1.2348387 |
| Rec.2020 to Display P3 | 1.3435783, -0.2821797, -0.0613986 | -0.0652975, 1.0757879, -0.0104905 | 0.0028218, -0.0195985, 1.0167767 |
| Rec.2020 to Rec.709 | 1.6604910, -0.5876411, -0.0728499 | -0.1245505, 1.1328999, -0.0083494 | -0.0181508, -0.1005789, 1.1187297 |

Metal matrices are column-major. Build them by passing rows and multiplying as `v * M`, or transpose once in Swift. A test must push pure red through the shader to catch a swap.

### The normal view, with no look

Linear AWG to linear P3, then a soft shoulder that keeps hue. Let L be the P3 luminance (0.2290 R + 0.6917 G + 0.0793 B). Up to 0.6 nothing changes. Above it, `L' = 0.6 + 0.4 d / (d + 0.4)` with `d = L - 0.6`, and all three channels are scaled by `L' / L`. Then clamp to 0...1. Values: 0.9 gives 0.7714, 1 gives 0.8, 4 gives 0.9579, 12 gives 0.9864. The shoulder comes from YouRec (MIT).

The drawable is `.bgr10a2Unorm` with the Display P3 color space on the `CAMetalLayer`, so the last step is the sRGB transfer curve.

### Frames that aren’t Log 2

Photo and RAW preview frames arrive with other tags. `FrameTap` turns the tags into a `FrameColour`, and every shader that reads frames follows it. `FrameColour.linearRec2020(y:cb:cr:)` in `CamCore` is the reference, with tests.

1. **Range:** full range is `Y / max` for luma and `(C - half) / max` for color. Video range is `(Y - 16u) / 219u` and `(C - 128u) / 224u`, where `u` is 1 at 8 bits and 4 at 10 bits.
2. **Matrix:** weights of red and blue in luma are 0.2627 and 0.0593 for BT.2020, 0.2126 and 0.0722 for BT.709, 0.299 and 0.114 for BT.601.
3. **Curve:** Apple Log, sRGB, Rec.709, or HLG. HLG is scaled so that its 75% signal becomes 1.0.
4. **Primaries:** Apple Wide Gamut, Rec.2020, Display P3 or Rec.709, to linear Rec.2020.

Bind 8-bit planes as `.r8Unorm` and `.rg8Unorm`. A frame without tags counts as `FrameColour.untagged` and is logged once.

## Where the picture clips

The camera’s highlights go flat at one Log code that depends on ISO. It stays put up to a knee, then climbs one stop per doubling of ISO:

```latex
h(\mathrm{ISO}) = H_0 + \max\!\left(0,\ \log_2 \frac{\mathrm{ISO}}{\mathrm{ISO}_k}\right), \qquad P_c = \mathrm{encode}\!\left(0.18 \cdot 2^{h}\right)
```

`h` is stops above middle grey. `ClipModel` holds H0 and the knee for one color channel of one lens. Published tests agree with H0 near 3.2 and disagree on the knee: ISO 125, 250 or 400. The built-in default uses 400, which warns early rather than late.

With H0 3.2 and the knee at ISO 250:

| ISO | up to 250 | 320 | 400 | 640 | 800 | 1250 | 1600 | 2000 and up |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Code | 0.7562 | 0.7865 | 0.8139 | 0.8717 | 0.8992 | 0.9541 | 0.9846 | 1.0 |
| 10-bit | 726 | 753 | 777 | 828 | 852 | 900 | 926 | 940 |

## Calibration

Run once per lens, from *Calibrate zebras* in the drawer. `Calibrator` takes the steps, `ClipCurve.fit` does the maths.

1. Mode `log2` at 24 fps, 3840 x 2160. The person points the phone at a bright lamp or window, so close that it fills the middle of the frame. Focus is locked at 0, the near end, to blur it.
2. White balance locks at 5600 K, tint 0. Shutter is 1/48 s. Iris is wide open. If the phone refuses all three by hand, `exposureChange` says so. Then leave the iris on auto, count a step only when the frames’ f-number is the same before and after the halved shutter of step 6, and skip the f/4 part of step 8. With fewer than 4 good points, keep the built-in curve and say so.
3. ISO steps: 55, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 5280. Leave out steps outside the format’s range.
4. Wait until the change shows in the frames, then 3 more frames, then measure 8. A frame shows it when its own Exif values match the request, or when its time is at or after `exposureSettledPTS`. If neither happens within 1.5 seconds, go on. A step belongs to the ISO that its frames name, because the zebras ask with that one.
5. For each channel, build a 1,024-bin histogram of R’, G’ and B’ over the central 25% of the picture. The plateau is the highest bin with at least 20% of the pixels within 2 codes of it, then moved to the average code of the pixels around it. Without that second part it would sit up to 2 codes too high, and the red stripes would miss half the lamp. A plateau less than 1 stop above middle grey never counts, because black is flat too and passes step 6. One bin is one 10-bit code. `ClipHistogram` in `CamCore` is the reference.
6. Confirm it: halve the shutter time. If the plateau moves by 2 codes or less, it is a real clip point. If not, the lamp isn’t bright enough. Skip the step and say so. The run starts once the lamp fills 30% of the target and passes this test at the lowest ISO. After four failures in a row on a flat target ISO 200 is enough, and the lower steps are then likely to be missing.
7. Fit red, green and blue separately. At least 4 points under code 0.995 are needed. If the fit misses by more than 0.006 RMS, `ClipCurve` keeps the measured points and interpolates between them.
8. Repeat ISO 100 and 800 at f/4, at 1/24 s, and at 3200 K. The iris of the 24 mm lens moves at full speed when all three values are set by hand, and that can be heard and felt. So check first, with a shutter time that is shorter by the same factor, that the lamp is bright enough for f/4. If it isn’t, leave the f/4 points out and the iris open. On the tested phone a room lamp wasn’t. Only the f/4 points need the test of step 6. The others have at least as much light as a point that passed it, and a camera that clips early at 1/24 s would fail it. If any plateau moves by more than 4 codes, save a note in the calibration and show it, because the model is then missing something.
9. If a RAW mode works, lock the same exposure, capture 8 RAW frames, and check that at least 20% of the pixels in the target sit within 2% of the white level. This proves the sensor itself clipped. A blown frame rarely shows which packing it has, so then the packing that finds more white counts. Without a RAW mode or without levels in the frames, the result says *not checked*.

**Why step 8 matters:** a measured iPhone 17 clipped 0.9 stop early when the shutter time came close to the frame time.

## Zebras

For each pixel, from the clean Log frame and before any look:

- **Red stripes** when any channel is at or above `P_c(ISO) - 2/876`.
- **Thin amber stripes** when no channel is red and any channel is at or above `encode(decode(P_c) * 2^(-1/3))`.
- Example: at a clip code of 0.7561687 the amber line is 0.7278527.
- Use the ISO that belongs to the frame. While ISO is changing, use the lower clip point of the two.
- Stripes run diagonally, 8 points wide, and move at 20 points a second so they can’t be mistaken for the scene. Amber stripes are 3 points wide.
- In RAW modes, turn the preview frames into Log 2 codes through their `FrameColour`, use the same rule, and mark the zebras *estimated* on screen. Reading the sensor values themselves would be exact, but the app doesn’t do that.
- Before calibration the stripes work with the built-in default and a small *Zebras uncalibrated* label.

## False color

Bands follow the scene, in stops from middle grey, and the top two follow the measured clip point:

| Band | Range | Code from | Color |
| --- | --- | --- | --- |
| Lost in noise | below -6 stops | 0 | purple |
| Deep shadow | -6 to -4 | 0.1659 | blue |
| Normal | everything else | 0.2162 | grey, the real luminance |
| Middle grey | -0.25 to +0.25 | 0.4681 to 0.5086 | green |
| Light skin | +0.75 to +1.25 | 0.5498 to 0.5915 | pink |
| Nearly clipped | the amber rule | from the clip point | yellow |
| Clipped | the red rule | from the clip point | red |

## Our own Log from sensor data

Used by the own Log mode and by its speed test, bench check 12. One compute pass per frame, straight from `btp2` to 4:2:2 Log 2 planes.

1. **Unpack.** Eight 12-bit samples sit in three little-endian 32-bit words w0, w1, w2: `w0 & FFF`, `(w0 >> 12) & FFF`, `(w0 >> 24) | ((w1 & F) << 8)`, `(w1 >> 4) & FFF`, `(w1 >> 16) & FFF`, `(w1 >> 28) | ((w2 & FF) << 4)`, `(w2 >> 8) & FFF`, `w2 >> 20`. Test bytes `23 c1 ab ff 1f 00 00 f8 7f 56 f4 de` give 123, ABC, FFF, 001, 800, 7FF, 456, DEF in hex. Respect `CVPixelBufferGetBytesPerRow`. **The order isn’t certain:** Apple documents none, and [one developer](https://developer.apple.com/forums/thread/824895) found the MIPI order on an iPhone 17 Pro Max: two samples in three bytes, the high eight bits of each, then the low half of the first in the low bits of the third byte and that of the second in its high bits. So `BayerPacking` knows both, and `BayerPacking.detect` picks the one that gives a smooth picture, or none for a frame that is black or blown all over. *Verify on phone.*
2. **Normalize:** `(raw - black) / (white - black)` from the buffer’s `kCVPixelBufferProResRAWKey_BlackLevel` and `_WhiteLevel`. Levels above 4095 are on a 16-bit scale: divide by 16. Apple guarantees these attachments only for decoded RAW files (bp16), so camera frames may lack them, although the same developer reports that theirs carry them. `BayerFrameValues` reads them and lists what is missing. If something is, bench check 9 decodes a frame of its short 24 mm RAW take to bp16, and own Log takes levels, pattern and matrix from there, on that lens only. The gains always have to come with the live frame, because those of a file belong to another light. *Verify on phone.*
3. **White balance:** multiply the red and blue sites by the buffer’s red and blue factors, scaled so the smallest of the three gains is 1. Then clip at 1.0. That clip keeps blown highlights white instead of pink. It comes before the demosaic, whose filters expect balanced channels.
4. **Demosaic** with the 5 x 5 Malvar-He-Cutler filters, then clip every channel at 1.0 again, because the filters overshoot next to bright edges. `malvar` in `CamCore/Colour/Bayer.swift` is the reference and handles all four patterns. Edges mirror by two so a site keeps its color.
5. **Color:** camera to XYZ with the buffer’s color matrix, then XYZ to AWG. Scale the matrix so that camera white has a luminance of 1, whatever scale the buffer uses. `GainFactor` isn’t needed then.
6. **Exposure:** multiply by `0.18 * 2^h(ISO)` from the lens’s green clip curve, which is `ClipCurve.linearClip(iso:)`. It doesn’t stop at 12, so exposure stays right at high ISO, and codes above 1 are cut off. A sensor-white pixel then lands exactly on the clip point that Apple’s Log would give it, so exposure, LUTs and zebras match the normal mode.
7. **Encode** with the Apple Log curve, convert with the BT.2020 matrix, write 10-bit planes, and attach the Log 2 tags. `BayerReference` in `CamCore` does steps 2 to 7 for one pixel and is what the shader is tested against.

The attachment names all start with `kCVPixelBufferProResRAWKey_`: `BlackLevel`, `WhiteLevel`, `WhiteBalanceRedFactor`, `WhiteBalanceBlueFactor`, `ColorMatrix` (nine 32-bit floats, row-major, camera to XYZ relative to D65), `GainFactor` and `RecommendedCrop`. The pattern is `kCVPixelBufferVersatileBayerKey_BayerPattern`. If no source gives a color matrix, own Log stays hidden: a guessed matrix would give wrong color that looks almost right.
