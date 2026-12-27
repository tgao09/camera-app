#include "CubeColour.h"

/// Same memory as `LiveLookUniforms` in Swift. The formulas are those of `LiveLookMath` in CamCore.
struct LiveLookUniforms {
    FrameDecode decode;
    float2 chromaOffset;        // where chroma sits beside its luma, as a part of the picture
    float2 blurStep;            // from one tap to the next, as a part of the picture
    float gain;                 // exposure, for a LUT that stands in for a film
    float mist;                 // the finished share, 0...0.35
    float halation;
    float grain;                // the finished amplitude
    float vignette;
    float cornerTangent;
    uint clipsBlack;            // film can't take negative light
    uint grainScale;            // whole pixels for one noise value
    uint2 grainOffset;
    uint firstRow;              // of the photo, for a strip
    float anamorphic;           // 0...1, the simulated lens
};

static float glowExcess(float level, float start) {
    float over = max(level - start, 0.0);
    return over * over / (over + 0.5);
}

/// What mist takes from a pixel to spread it. All channels are scaled alike, so the hue stays.
static float3 mistPart(float3 light) {
    float level = max(light.r, max(light.g, light.b));
    return max(light, 0.0) * (glowExcess(level, 1.0) / max(level, 1.0));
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
    // With mist or halation, `liveLookCompose` does this after the glow.
    if (u.mist == 0.0 && u.halation == 0.0) { light = throughLens(light, place, size, u); }
    output.write(float4(light, 1.0), place);
}

/// Half the size, and only what glows: mist in RGB, red halation in alpha.
kernel void liveLookBright(texture2d<float, access::read> input [[texture(0)]],
                           texture2d<float, access::write> output [[texture(1)]],
                           uint2 place [[thread_position_in_grid]]) {
    if (place.x >= output.get_width() || place.y >= output.get_height()) { return; }
    uint2 last = uint2(input.get_width() - 1, input.get_height() - 1);
    float4 sum = float4(0.0);
    for (uint index = 0; index < 4; index++) {
        float3 light = input.read(min(place * 2 + uint2(index & 1, index >> 1), last)).rgb;
        sum += float4(mistPart(light), glowExcess(light.r, 2.0));
    }
    output.write(sum * 0.25, place);
}

/// The same for a whole photo of any size, which goes into small blurred pictures at once.
kernel void liveLookPhotoBright(texture2d<float, access::read> input [[texture(0)]],
                                texture2d<float, access::write> output [[texture(1)]],
                                uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    uint2 whole = uint2(input.get_width(), input.get_height());
    uint2 from = place * whole / size;
    uint2 to = max((place + 1) * whole / size, from + 1);
    float4 sum = float4(0.0);
    for (uint y = from.y; y < to.y; y++) {
        for (uint x = from.x; x < to.x; x++) {
            float3 light = input.read(uint2(x, y)).rgb;
            sum += float4(mistPart(light), glowExcess(light.r, 2.0));
        }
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

/// A quarter of the size, and only lamps and reflections.
kernel void liveLookStreakBright(texture2d<float, access::read> input [[texture(0)]],
                                 texture2d<float, access::write> output [[texture(1)]],
                                 uint2 place [[thread_position_in_grid]]) {
    if (place.x >= output.get_width() || place.y >= output.get_height()) { return; }
    uint2 last = uint2(input.get_width() - 1, input.get_height() - 1);
    float sum = 0.0;
    for (uint y = 0; y < 4; y++) {
        for (uint x = 0; x < 4; x++) {
            float3 light = input.read(min(place * 4 + uint2(x, y), last)).rgb;
            // Held at 8, or one reflection of the sun would paint the whole row.
            sum += min(glowExcess(max(light.r, max(light.g, light.b)), 1.5), 8.0);
        }
    }
    output.write(float4(sum / 16.0), place);
}

/// Adds the blurred row in the blue of coated glass.
kernel void liveLookStreak(texture2d<float, access::read> input [[texture(0)]],
                           texture2d<float> streaks [[texture(1)]],
                           texture2d<float, access::write> output [[texture(2)]],
                           constant LiveLookUniforms &u [[buffer(0)]],
                           uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float streak = streaks.sample(linearSampler, (float2(place) + 0.5) / float2(size), level(0.0)).r;
    output.write(float4(input.read(place).rgb + float3(0.12, 0.42, 1.0) * (streak * 0.5 * u.anamorphic), 1.0), place);
}

/// Mist moves a part of each highlight into its glow. Halation adds red light around the brightest ones.
static float3 withGlow(float3 light, float2 uv, texture2d<float> glow2, texture2d<float> glow4, texture2d<float> glow8,
                       texture2d<float> glow16, constant LiveLookUniforms &u) {
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float4 glow = (glow2.sample(linearSampler, uv, level(0.0)) + glow4.sample(linearSampler, uv, level(0.0))
                   + glow8.sample(linearSampler, uv, level(0.0)) + glow16.sample(linearSampler, uv, level(0.0))) * 0.25;
    light += (glow.rgb - mistPart(light)) * u.mist;
    light.r += glow.a * u.halation;
    return light;
}

kernel void liveLookCompose(texture2d<float, access::read> input [[texture(0)]],
                            texture2d<float> glow2 [[texture(1)]],
                            texture2d<float> glow4 [[texture(2)]],
                            texture2d<float> glow8 [[texture(3)]],
                            texture2d<float> glow16 [[texture(4)]],
                            texture2d<float, access::write> output [[texture(5)]],
                            constant LiveLookUniforms &u [[buffer(0)]],
                            uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    float2 uv = (float2(place) + 0.5) / float2(size);
    float3 light = withGlow(input.read(place).rgb, uv, glow2, glow4, glow8, glow16, u);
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
                          texture2d<float> glow2 [[texture(3)]],
                          texture2d<float> glow4 [[texture(4)]],
                          texture2d<float> glow8 [[texture(5)]],
                          texture2d<float> glow16 [[texture(6)]],
                          texture2d<float, access::write> output [[texture(7)]],
                          constant LiveLookUniforms &u [[buffer(0)]],
                          constant CubeUniforms &cube [[buffer(1)]],
                          uint2 strip [[thread_position_in_grid]]) {
    if (strip.x >= output.get_width() || strip.y >= output.get_height()) { return; }
    uint2 place = uint2(strip.x, strip.y + u.firstRow);
    uint2 size = uint2(input.get_width(), input.get_height());
    float3 light = input.read(place).rgb;
    if (u.mist > 0.0 || u.halation > 0.0) {
        light = withGlow(light, (float2(place) + 0.5) / float2(size), glow2, glow4, glow8, glow16, u);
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
