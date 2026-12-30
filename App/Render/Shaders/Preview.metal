#include "PreviewColour.h"

/// Same memory as `PreviewUniforms` in Swift.
struct PreviewUniforms {
    FrameDecode decode;
    float3 redAt;               // at or above: this channel is clipped
    float3 amberAt;             // at or above, below red: nearly clipped
    float4 redStripe;
    float4 amberStripe;
    float4 noise;               // false color bands
    float4 deepShadow;
    float4 middleGrey;
    float4 lightSkin;
    float4 nearlyClipped;
    float4 clipped;
    float stripeOffset;         // points
    float pointsPerPixel;
    uint overlay;               // 0 nothing, 1 zebras, 2 false color
    uint clipsOnCodes;          // 1: the limits above are for the frame's own R'G'B', not for Log 2 codes
    uint hasLook;
    uint turn;                  // quarter turns of the picture, clockwise
    uint2 padding;
};

struct PreviewVertex {
    float4 position [[position]];
    float2 uv;
};

/// One triangle that covers the viewport, which is the picture's rectangle.
vertex PreviewVertex previewVertex(uint id [[vertex_id]], constant PreviewUniforms &u [[buffer(0)]]) {
    float2 corner = float2((id << 1) & 2, id & 2);
    PreviewVertex out;
    out.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
    // `ScreenTurn.cameraPoint` in CamCore.
    out.uv = u.turn == 1 ? float2(corner.y, 1.0 - corner.x) : u.turn == 2 ? 1.0 - corner : corner;
    return out;
}

static float3 falseColour(float3 linear, bool red, bool amber, constant PreviewUniforms &u) {
    if (red) { return u.clipped.rgb; }
    if (amber) { return u.nearlyClipped.rgb; }
    float luminance = dot(u.decode.toRec2020 * linear, float3(0.2627, 0.6780, 0.0593));
    float stops = log2(max(luminance, 1e-6) / 0.18);
    if (stops < -6.0) { return u.noise.rgb; }
    if (stops < -4.0) { return u.deepShadow.rgb; }
    if (abs(stops) <= 0.25) { return u.middleGrey.rgb; }
    if (stops >= 0.75 && stops <= 1.25) { return u.lightSkin.rgb; }
    return displayEncode(float3(viewShoulder(luminance)));
}

/// Clip check on the clean codes, then the look or the normal view, then the overlay on top.
fragment float4 previewFragment(PreviewVertex in [[stage_in]],
                                texture2d<float> luma [[texture(0)]],
                                texture2d<float> chroma [[texture(1)]],
                                texture2d<float> look [[texture(2)]],
                                constant PreviewUniforms &u [[buffer(0)]]) {
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float3 code = frameCodes(luma.sample(linearSampler, in.uv).r, chroma.sample(linearSampler, in.uv).rg, u.decode);
    float3 linear = frameLinear(code, u.decode);
    float3 picture = u.hasLook != 0 ? clamp(look.sample(linearSampler, in.uv).rgb, 0.0, 1.0)
                                    : normalView(u.decode.toP3 * linear);
    float3 shown = displayEncode(picture);
    if (u.overlay == 0) { return float4(shown, 1.0); }

    float3 checked = u.clipsOnCodes != 0 ? code : log2Codes(code, linear, u.decode);
    bool red = any(checked >= u.redAt);
    bool amber = !red && any(checked >= u.amberAt);
    if (u.overlay == 2) { return float4(falseColour(linear, red, amber, u), 1.0); }

    // Diagonal stripes: one every 16 points, 8 points wide for red and 3 for amber.
    float across = (in.position.x + in.position.y) * 0.70710678 * u.pointsPerPixel + u.stripeOffset;
    float place = fract(across / 16.0) * 16.0;
    if (red && place < 8.0) { shown = u.redStripe.rgb; }
    if (amber && place < 3.0) { shown = u.amberStripe.rgb; }
    return float4(shown, 1.0);
}

/// Linear Rec.2020 of the frame and nothing else. `AppTests` compare it with `FrameColour.linearRec2020`.
fragment float4 previewLinearFragment(PreviewVertex in [[stage_in]],
                                      texture2d<float> luma [[texture(0)]],
                                      texture2d<float> chroma [[texture(1)]],
                                      constant PreviewUniforms &u [[buffer(0)]]) {
    constexpr sampler nearestSampler(filter::nearest, address::clamp_to_edge);
    float3 code = frameCodes(luma.sample(nearestSampler, in.uv).r, chroma.sample(nearestSampler, in.uv).rg, u.decode);
    return float4(u.decode.toRec2020 * frameLinear(code, u.decode), 1.0);
}
