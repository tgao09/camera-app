#include "CubeColour.h"

/// Same memory as `LiveLookUniforms` in Swift. The formulas are those of `LiveLookMath` in CamCore.
struct LiveLookUniforms {
    FrameDecode decode;
    float2 chromaOffset;        // where chroma sits beside its luma, as a part of the picture
    float2 blurStep;            // from one tap to the next, as a part of the picture
    float gain;                 // exposure, for a LUT that stands in for a film
    float mist;                 // the finished share of the light that the filter scatters
    float halation;             // the finished share near a lamp
    float grain;                // the finished amplitude
    float vignette;
    float cornerTangent;
    uint clipsBlack;            // film can't take negative light
    uint grainScale;            // whole pixels for one noise value
    uint2 grainOffset;
    uint firstRow;              // of the photo, for a strip
    float anamorphic;           // 0...1, the simulated lens
    float4 flare;               // the coating's color, and in w how much of it the flares take
    float4 share;               // of a glow's own picture, the rest comes from the wider one: mist in rgb, halation in a
    float farHalation;          // the finished share further out
    float saturation;           // 1 = the light as it is
};

static float brightest(float3 light) { return max(light.r, max(light.g, light.b)); }

/// `LiveLookMath.lampLight` in CamCore: the light a lamp really had above what the camera could record.
static float lampLight(float level) {
    float stops = log2(max(level, 1.0));
    return 12.0 * smoothstep(0.0, 0.7, stops) * (1.0 + 0.35 * max(stops - 0.7, 0.0));
}

/// What a pixel sends into the glow: all of its light and a lamp's hidden part for mist, and the red of lamps for halation.
/// `around` is the light at the rim of lamps, blurred. A clipped lamp is white in the file, so its color comes from there.
static float4 glowSource(float3 light, float3 around) {
    float level = brightest(light), lamp = lampLight(level);
    if (lamp <= 0.0) { return float4(light, 0.0); }
    float nearby = brightest(around);
    float3 color = mix(max(light, 0.0) / level, around / max(nearby, 1e-5),
                       smoothstep(1.0, 1.5, level) * saturate(nearby / 0.005));
    return float4(light + color * lamp, color.r * lamp);
}

/// The last steps before the film or the LUT: the lens darkens its corners, then the exposure.
static float3 throughLens(float3 light, uint2 place, uint2 size, constant LiveLookUniforms &u) {
    float2 middle = float2(size) * 0.5;
    float2 fromMiddle = float2(place) + 0.5 - middle;
    float tangent2 = dot(fromMiddle, fromMiddle) / dot(middle, middle) * u.cornerTangent * u.cornerTangent;
    float cosine2 = 1.0 / (1.0 + tangent2);
    return light * mix(1.0, cosine2 * cosine2, u.vignette) * u.gain;
}

/// `LiveLookMath.bent` in CamCore, for places of 0...1.
static float2 bentPlace(float2 uv, float amount) {
    const float bend = 0.09;
    float2 p = uv * 2.0 - 1.0;
    float scale = (1.0 + bend * amount * (0.75 * p.x * p.x + 0.25 * p.y * p.y)) / (1.0 + bend * amount);
    return p * scale * 0.5 + 0.5;
}

/// A camera frame in linear Rec.2020, at the size of the preview.
kernel void liveLookDecode(texture2d<float> luma [[texture(0)]],
                           texture2d<float> chroma [[texture(1)]],
                           texture2d<float, access::write> output [[texture(2)]],
                           constant LiveLookUniforms &u [[buffer(0)]],
                           uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(place) + 0.5) / float2(size);
    if (u.anamorphic > 0.0) { uv = bentPlace(uv, u.anamorphic); }
    float3 code = frameCodes(luma.sample(linearSampler, uv, level(0.0)).r,
                             chroma.sample(linearSampler, uv + u.chromaOffset, level(0.0)).rg, u.decode);
    float3 light = u.decode.toRec2020 * frameLinear(code, u.decode);
    if (u.clipsBlack != 0) { light = max(light, 0.0); }
    // After the clip and with these weights, as the film engine does it for photos.
    if (u.saturation != 1.0) { light = mix(float3(dot(light, float3(0.2627002, 0.6779981, 0.0593017))), light, u.saturation); }
    // With mist or halation, `liveLookCompose` does this after the glow.
    if (u.mist == 0.0 && u.halation == 0.0) { light = throughLens(light, place, size, u); }
    output.write(float4(light, 1.0), place);
}

/// Light that is bright but not clipped, so it surely has its own color: the rim of lamps. A quarter of the size of what glows.
kernel void liveLookRim(texture2d<float, access::read> input [[texture(0)]],
                        texture2d<float, access::write> output [[texture(1)]],
                        uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    uint2 whole = uint2(input.get_width(), input.get_height());
    uint2 from = place * whole / size;
    uint2 to = max((place + 1) * whole / size, from + 1);
    float3 sum = float3(0.0);
    for (uint y = from.y; y < to.y; y++) {
        for (uint x = from.x; x < to.x; x++) {
            float3 light = max(input.read(uint2(x, y)).rgb, 0.0);
            float level = brightest(light);
            sum += light * (smoothstep(0.6, 1.0, level) * (1.0 - smoothstep(1.0, 1.5, level)));
        }
    }
    output.write(float4(sum / float((to.x - from.x) * (to.y - from.y)), 1.0), place);
}

/// The light that glows, for a picture of any size: mist in rgb, halation in alpha.
kernel void liveLookBright(texture2d<float, access::read> input [[texture(0)]],
                           texture2d<float> rim [[texture(1)]],
                           texture2d<float, access::write> output [[texture(2)]],
                           uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float3 around = rim.sample(linearSampler, (float2(place) + 0.5) / float2(size), level(0.0)).rgb;
    uint2 whole = uint2(input.get_width(), input.get_height());
    uint2 from = place * whole / size;
    uint2 to = max((place + 1) * whole / size, from + 1);
    float4 sum = float4(0.0);
    for (uint y = from.y; y < to.y; y++) {
        for (uint x = from.x; x < to.x; x++) { sum += glowSource(input.read(uint2(x, y)).rgb, around); }
    }
    output.write(sum / float((to.x - from.x) * (to.y - from.y)), place);
}

/// Half the size again.
kernel void liveLookHalve(texture2d<float> input [[texture(0)]],
                          texture2d<float, access::write> output [[texture(1)]],
                          uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    output.write(input.sample(linearSampler, (float2(place) + 0.5) / float2(size), level(0.0)), place);
}

/// Adds the wider glow to a narrower one. Each is blurred after this, so the coarse pixels of the wide one don't show.
kernel void liveLookGather(texture2d<float, access::read> own [[texture(0)]],
                           texture2d<float> wider [[texture(1)]],
                           texture2d<float, access::write> output [[texture(2)]],
                           constant LiveLookUniforms &u [[buffer(0)]],
                           uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float4 wide = wider.sample(linearSampler, (float2(place) + 0.5) / float2(size), level(0.0));
    output.write(mix(wide, own.read(place), u.share), place);
}

/// Nine taps along one direction, a bell curve with a width of two taps.
kernel void liveLookBlur(texture2d<float> input [[texture(0)]],
                         texture2d<float, access::write> output [[texture(1)]],
                         constant LiveLookUniforms &u [[buffer(0)]],
                         uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    const float weights[5] = { 0.20416369, 0.18017382, 0.12383154, 0.06628225, 0.02763055 };
    float2 uv = (float2(place) + 0.5) / float2(size);
    float4 sum = input.sample(linearSampler, uv, level(0.0)) * weights[0];
    for (int tap = 1; tap < 5; tap++) {
        float2 away = u.blurStep * float(tap);
        sum += (input.sample(linearSampler, uv + away, level(0.0))
                + input.sample(linearSampler, uv - away, level(0.0))) * weights[tap];
    }
    output.write(sum, place);
}

/// Colors of flares are equally bright, only blue can't be as bright as white.
static float3 evenly(float3 color) { return color * (0.62 / max(dot(color, float3(0.2627, 0.6780, 0.0593)), 0.25)); }

/// `flare` holds light in its lamp's color, and in alpha how much of it. `share` of the tint reaches it.
static float3 coated(float4 flare, float share, constant LiveLookUniforms &u) {
    return mix(flare.rgb, evenly(u.flare.rgb) * flare.a, u.flare.w * share);
}

/// `LiveLookMath.flareStrength` in CamCore: nothing below 0.5, then a slow start and no step anywhere.
static float flareStrength(float level) {
    float t = log2(max(level, 1e-6) * 2.0) * 0.5;
    float rise = saturate(t);
    return 12.0 * rise * rise * rise * rise * (1.0 + 0.6 * log2(1.0 + max(t - 1.0, 0.0) * 2.0));
}

/// The simulated lens, first step, at a quarter of the size. `whole` gets the light, and in alpha how much of a flare it
/// makes. `seen` gets only bright light that surely has its own color.
kernel void liveLookLensParts(texture2d<float, access::read> input [[texture(0)]],
                              texture2d<float, access::write> whole [[texture(1)]],
                              texture2d<float, access::write> seen [[texture(2)]],
                              constant LiveLookUniforms &u [[buffer(0)]],
                              uint2 place [[thread_position_in_grid]]) {
    if (place.x >= whole.get_width() || place.y >= whole.get_height()) { return; }
    uint2 last = uint2(input.get_width() - 1, input.get_height() - 1);
    float4 all = float4(0.0);
    float3 own = float3(0.0);
    for (uint y = 0; y < 4; y++) {
        for (uint x = 0; x < 4; x++) {
            // Before the exposure of the look, because clipping happened in the camera.
            float3 light = max(input.read(min(place * 4 + uint2(x, y), last)).rgb / u.gain, 0.0);
            float level = brightest(light);
            all += float4(light, flareStrength(level));
            // At low ISO the sensor ends at 2, eleven times middle grey. At high ISO it goes on, and then this is no harm.
            own += light * ((1.0 - smoothstep(1.1, 1.8, level)) * smoothstep(0.15, 0.9, level));
        }
    }
    whole.write(all / 16.0, place);
    seen.write(float4(own / 16.0, 1.0), place);
}

/// Second step: the light that makes flares, and in alpha its strength. A clipped lamp is white in the file, so its color
/// comes from the light right around it, which is `seen` after a blur.
kernel void liveLookLensSource(texture2d<float, access::read> whole [[texture(0)]],
                               texture2d<float, access::read> seen [[texture(1)]],
                               texture2d<float, access::write> output [[texture(2)]],
                               uint2 place [[thread_position_in_grid]]) {
    if (place.x >= output.get_width() || place.y >= output.get_height()) { return; }
    float4 light = whole.read(place);
    float3 around = seen.read(place).rgb;
    float level = brightest(light.rgb), nearby = brightest(around);
    float3 color = mix(light.rgb / max(level, 1e-4), around / max(nearby, 1e-5),
                       smoothstep(1.1, 1.8, level) * saturate(nearby / 0.02));
    output.write(float4(evenly(color) * light.a, light.a), place);
}

/// Third step: one thin line per lamp. `beam` is the source, blurred along the column, so every lamp has one peak there,
/// and only the peak stays. Bright and large lamps get a slightly thicker line with a soft layer around it, and the
/// line itself gives that light. A window or a sky has no peak, and makes no flare.
kernel void liveLookLensRidge(texture2d<float> beam [[texture(0)]],
                              texture2d<float, access::write> output [[texture(1)]],
                              constant LiveLookUniforms &u [[buffer(0)]],
                              uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(place) + 0.5) / float2(size);
    float4 light = beam.sample(s, uv, level(0.0));
    if (light.a <= 1e-4) {
        output.write(float4(0.0), place);
        return;
    }
    float peak = light.a, darkestAbove = light.a, darkestBelow = light.a;
    for (int tap = 1; tap <= 18; tap++) {
        float2 away = u.blurStep * float(tap);
        float below = beam.sample(s, uv + away, level(0.0)).a, above = beam.sample(s, uv - away, level(0.0)).a;
        if (tap <= 12) { peak = max(peak, max(above, below)); }
        darkestAbove = min(darkestAbove, above);
        darkestBelow = min(darkestBelow, below);
    }
    // It has to get darker both above and below. Along the side of a window every row would be a peak.
    float lamp = smoothstep(0.05, 0.4, 1.0 - max(darkestAbove, darkestBelow) / peak);
    // Away from the middle a lens passes less.
    float2 p = uv * 2.0 - 1.0;
    float passed = 1.0 - 0.38 * saturate(p.x * p.x * 0.8 + p.y * p.y * 0.3);
    float power = peak * passed / (peak * passed + 5.0), soft = power * power, ratio = light.a / peak;
    float thin = mix(100.0, 30.0, power);
    lamp *= (1.0 - soft) * pow(ratio, thin) + soft / 3.0 * pow(ratio, thin / 9.0);
    // It also shifts the color a little there.
    output.write(light * (lamp * passed) * float4(1.0 + 0.10 * p.x, 1.0, 1.0 - 0.14 * p.x, 1.0), place);
}

/// `LiveLookMath.edgeSoftness`: how soft the lens is at a place, 0 in the middle and up to 1.2 in its worst corner.
static float edgeSoftness(float x, float y) {
    const float turn = 2.0 * M_PI_F;
    float across = x - 0.10, down = y + 0.12;
    float reach = sqrt(across * across + 0.35 * down * down);
    float start = 0.42 + 0.07 * sin(turn * (0.35 * x + 0.60 * y) + 0.9) + 0.04 * sin(turn * (0.90 * x - 0.75 * y) + 2.6);
    float t = max(reach - start, 0.0) / 0.80;
    float uneven = 1.0 - 0.18 * x * y + 0.16 * sin(turn * (0.45 * x + 0.80 * y) + 4.4)
        + 0.09 * sin(turn * (1.30 * x - 1.10 * y) + 1.7);
    return min(t * sqrt(t) * uneven, 1.2);
}

/// The soft sides of the lens. The spot is an oval that leans with its place and has a longer tail on its outer side.
static float3 throughEdge(texture2d<float> input, float2 uv, float amount) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 light = input.sample(s, uv, level(0.0)).rgb;
    float x = uv.x * 2.0 - 1.0, y = uv.y * 2.0 - 1.0;
    float soft = edgeSoftness(x, y) * amount;
    if (soft <= 0.0) { return light; }
    // `edgeWidth` of `LiveLookMath`, as a part of the width. Heights need the shape of the picture.
    float width = soft * 4.6 / 1600.0, shape = float(input.get_width()) / float(input.get_height());
    float2 wide = float2(1.0, 0.10 + 0.35 * x * y) * float2(width, width * shape);
    float2 high = float2(-0.12 * x * y, 1.0) * float2(width, width * shape) * (0.45 + 0.15 * x - 0.10 * y);
    // Sixteen places in a disc, evenly spaced across it, so that a thin upright line at 4K hardly falls into several.
    float3 sum = float3(0.0);
    float weights = 0.0;
    for (int i = 0; i < 16; i++) {
        float across = (float(i) + 0.5) / 8.0 - 1.0, tall = sqrt(1.0 - across * across);
        float2 spot = float2(across, (2.0 * fract(float(i) * 0.618034 + 0.5) - 1.0) * tall);
        float weight = tall * (1.0 - 0.6 * dot(spot, spot));
        // Light from the inner side is what ends up on the outer one.
        spot.x *= 1.0 - (spot.x > 0.0 ? 0.25 : -0.25) * x;
        sum += input.sample(s, uv + wide * spot.x + high * spot.y, level(0.0)).rgb * weight;
        weights += weight;
    }
    return sum / weights;
}

/// Last step. Each row is wider than the one before, so a flare falls off fast near its lamp and slowly far away. Near the
/// lamp it keeps the lamp's color, further out it gets that of the coating. What makes it uneven depends on the place
/// alone, as in real glass, so nothing flickers. No glow around lamps: away from the lines the picture stays as it was,
/// only softer towards its sides (`throughEdge`).
kernel void liveLookLensJoin(texture2d<float> input [[texture(0)]],
                             texture2d<float> row1 [[texture(1)]],
                             texture2d<float> row2 [[texture(2)]],
                             texture2d<float> row3 [[texture(3)]],
                             texture2d<float> row4 [[texture(4)]],
                             texture2d<float> soft3 [[texture(5)]],
                             texture2d<float> soft4 [[texture(6)]],
                             texture2d<float, access::write> output [[texture(7)]],
                             constant LiveLookUniforms &u [[buffer(0)]],
                             uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    // `flareShare` and `secondShare` of `LiveLookMath`.
    const float flareShare = 0.075, secondShare = 0.22;
    float2 uv = (float2(place) + 0.5) / float2(size);
    float x = uv.x * 2.0 - 1.0, y = uv.y * 2.0 - 1.0;
    float3 light = throughEdge(input, uv, u.anamorphic);

    // Slow waves in strength, color and thickness.
    const float turn = 2.0 * M_PI_F;
    float strength = 0.5 * sin(turn * (1.15 * x + 0.35 * y) + 0.8) + 0.32 * sin(turn * (2.6 * x - 0.5 * y) + 2.1)
        + 0.18 * sin(turn * (4.7 * x + 0.8 * y) + 4.0);
    float hue = 0.6 * sin(turn * (0.8 * x - 0.3 * y) + 3.4) + 0.4 * sin(turn * (1.9 * x + 0.6 * y) + 0.5);
    float thickness = 0.25 * sin(turn * (0.95 * x + 0.4 * y) + 5.2);

    // The wide rows are drawn at another scale about the middle, so a lamp at the side has one longer arm.
    float2 fromMiddle = float2(uv.x - 0.5, 0.0), middle = float2(0.5, uv.y);
    float2 place3 = middle + fromMiddle * 0.90, place4 = middle + fromMiddle * 1.16;
    float4 tail3 = mix(row3.sample(s, place3, level(0.0)), soft3.sample(s, place3, level(0.0)), 0.45 + thickness);
    float4 tail4 = mix(row4.sample(s, place4, level(0.0)), soft4.sample(s, place4, level(0.0)), 0.62 + thickness);
    float3 flare = coated(row1.sample(s, uv, level(0.0)), 0.2, u) * 0.75
        + coated(row2.sample(s, middle + fromMiddle * 0.97, level(0.0)), 0.55, u) * (0.75 * (1.0 + 0.12 * strength));
    flare += (coated(tail3, 1.0, u) * (0.62 * (1.0 + 0.42 * x))
              + coated(tail4, 1.0, u) * float3(0.90, 1.0, 1.14) * (0.42 * (1.0 - 0.30 * x))) * (1.0 + 0.45 * strength);
    // Two dimmer lines beside it, a little tilted.
    float2 up = float2(0.0, (4.2 + 2.2 * y + 1.8 * x * y) / 900.0 + x * 0.0030);
    float2 down = float2(0.0, (2.8 * x - 6.6) / 900.0 - x * 0.0036);
    flare += (coated(soft3.sample(s, middle + fromMiddle * 0.94 + up, level(0.0)), 1.0, u) * ((1.0 - 0.5 * x) * (1.0 + 0.5 * hue))
              + coated(soft4.sample(s, middle + fromMiddle * 1.08 + down, level(0.0)), 1.0, u)
                  * (1.2 * (1.0 + 0.6 * x) * (1.0 - 0.5 * hue))) * (2.0 * secondShare);
    flare *= float3(1.0 + 0.13 * hue, 1.0 - 0.02 * hue, 1.0 - 0.13 * hue);
    // Bright places keep their color.
    float level0 = max(brightest(light) / u.gain, 0.0);
    output.write(float4(light + flare * (flareShare * u.gain * u.anamorphic / (1.0 + level0 * level0)), 1.0), place);
}

/// `LiveLookMath.haloLight` in CamCore: a window is as white as a lamp in the file, but far less bright, so light from a
/// large area counts for less. It never passes `most`.
static float haloLight(float light, float most) {
    float some = max(light, 0.0);
    return some / (1.0 + some / most);
}

/// A mist filter scatters the same share of all light, so lamps glow in their own color and the darks near them lift a
/// little. Halation is the light of lamps that comes back from behind the film: orange right at the lamp, where it still
/// reaches the green layer, and red further out. Both leave an evenly lit area as it is, and never darken a lamp.
static float3 withGlow(float3 light, float2 uv, texture2d<float> rim, texture2d<float> fine, texture2d<float> wide,
                       constant LiveLookUniforms &u) {
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float4 near = fine.sample(linearSampler, uv, level(0.0)), far = wide.sample(linearSampler, uv, level(0.0));
    float4 own = glowSource(light, rim.sample(linearSampler, uv, level(0.0)).rgb);
    float3 scattered = mix(far.rgb, near.rgb, 0.12) - own.rgb;
    float added = brightest(scattered);
    if (added > 0.0) { scattered *= haloLight(added, 3.0) / added; }
    float3 halo = float3(1.0, 0.30, 0.02) * (haloLight(near.a - own.a, 6.0) * u.halation)
        + float3(1.0, 0.12, 0.02) * (haloLight(far.a - own.a, 6.0) * u.farHalation);
    float plain = 1.0 - smoothstep(1.0, 1.5, brightest(light));
    return light + max(scattered, -max(light, 0.0) * plain) * u.mist + halo;
}

kernel void liveLookCompose(texture2d<float, access::read> input [[texture(0)]],
                            texture2d<float> rim [[texture(1)]],
                            texture2d<float> fine [[texture(2)]],
                            texture2d<float> wide [[texture(3)]],
                            texture2d<float, access::write> output [[texture(4)]],
                            constant LiveLookUniforms &u [[buffer(0)]],
                            uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    float2 uv = (float2(place) + 0.5) / float2(size);
    float3 light = withGlow(input.read(place).rgb, uv, rim, fine, wide, u);
    output.write(float4(throughLens(light, place, size, u), 1.0), place);
}

/// Noise on the finished picture, most in the mid-tones and none in black and white.
static float3 withGrain(float3 linear, float noise, constant LiveLookUniforms &u) {
    float3 code = displayEncode(clamp(linear, 0.0, 1.0));
    code = clamp(code + noise * u.grain * 4.0 * code * (1.0 - code), 0.0, 1.0);
    return select(pow((code + 0.055) / 1.055, float3(2.4)), code / 12.92, code <= 0.04045);
}

kernel void liveLookGrain(texture2d<float, access::read> input [[texture(0)]],
                          texture2d<float, access::read> noise [[texture(1)]],
                          texture2d<float, access::write> output [[texture(2)]],
                          constant LiveLookUniforms &u [[buffer(0)]],
                          uint2 place [[thread_position_in_grid]]) {
    if (place.x >= output.get_width() || place.y >= output.get_height()) { return; }
    uint2 tile = (place / u.grainScale + u.grainOffset) % uint2(noise.get_width(), noise.get_height());
    output.write(float4(withGrain(input.read(place).rgb, noise.read(tile).r, u), 1.0), place);
}

/// Some rows of a photo in linear Rec.2020 through a LUT, with everything the steps above do to a frame. In one go,
/// because each step in between would need a texture as large as the strip.
kernel void liveLookPhoto(texture2d<float, access::read> input [[texture(0)]],
                          texture3d<float, access::read> table [[texture(1)]],
                          texture2d<float> noise [[texture(2)]],
                          texture2d<float> rim [[texture(3)]],
                          texture2d<float> fine [[texture(4)]],
                          texture2d<float> wide [[texture(5)]],
                          texture2d<float, access::write> output [[texture(6)]],
                          constant LiveLookUniforms &u [[buffer(0)]],
                          constant CubeUniforms &cube [[buffer(1)]],
                          uint2 strip [[thread_position_in_grid]]) {
    if (strip.x >= output.get_width() || strip.y >= output.get_height()) { return; }
    uint2 place = uint2(strip.x, strip.y + u.firstRow);
    uint2 size = uint2(input.get_width(), input.get_height());
    float3 light = input.read(place).rgb;
    if (u.mist > 0.0 || u.halation > 0.0) {
        light = withGlow(light, (float2(place) + 0.5) / float2(size), rim, fine, wide, u);
    }
    float3 look = cubeLook(float3(0.0), throughLens(light, place, size, u), table, cube);
    if (u.grain > 0.0) {
        // Soft grains of several pixels in a large photo, where the preview has one pixel.
        constexpr sampler tiles(filter::linear, address::repeat);
        float2 spot = (float2(place) + 0.5) / float(u.grainScale) + float2(u.grainOffset);
        look = withGrain(look, noise.sample(tiles, spot / float2(noise.get_width(), noise.get_height()), level(0.0)).r, u);
    }
    output.write(float4(look, 1.0), strip);
}
