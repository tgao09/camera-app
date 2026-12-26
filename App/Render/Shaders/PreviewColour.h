// Turns the samples of a camera frame into light. Shared by every shader that reads frames.
// The numbers come from CamCore through `FrameDecode` in PreviewUniforms.swift, so there is one source for them.
#ifndef PREVIEW_COLOUR_H
#define PREVIEW_COLOUR_H

#include <metal_stdlib>
using namespace metal;

/// Same memory as `FrameDecode` in Swift.
struct FrameDecode {
    float3x3 toCodes;       // whole code values (Y, Cb, Cr) to R'G'B', after `codeOffset`
    float3x3 toRec2020;     // linear light of the frame to linear Rec.2020
    float3x3 toP3;          // the same to linear Display P3
    float3x3 toWideGamut;   // the same to linear Apple Wide Gamut
    float3 codeOffset;
    float sampleScale;      // what a sample of 0...1 is multiplied with to get whole code values
    uint transfer;          // 0 Apple Log, 1 sRGB, 2 Rec.709, 3 HLG
    uint isLog2;            // 1: R'G'B' already are Apple Log 2 codes
    uint padding;
};

/// R'G'B' from one luma sample and one chroma sample.
static inline float3 frameCodes(float luma, float2 chroma, constant FrameDecode &decode) {
    return decode.toCodes * (float3(luma, chroma.x, chroma.y) * decode.sampleScale) + decode.codeOffset;
}

static inline float3 appleLogDecode(float3 code) {
    const float r0 = -0.05641088, c = 47.28711236, beta = 0.00964052;
    const float gamma = 0.08550479, delta = 0.69336945, pt = 0.2085553;
    float3 toe = sqrt(max(code, 0.0) / c) + r0;
    float3 body = exp2((code - delta) / gamma) - beta;
    return select(body, toe, code < pt);
}

static inline float3 appleLogEncode(float3 linear) {
    const float r0 = -0.05641088, rt = 0.01, c = 47.28711236, beta = 0.00964052;
    const float gamma = 0.08550479, delta = 0.69336945;
    float3 lifted = max(linear - r0, 0.0);
    float3 toe = c * lifted * lifted;
    float3 body = gamma * log2(max(linear + beta, 1e-6)) + delta;
    return select(body, toe, linear < rt);
}

/// HLG signal to scene light, before it is scaled.
static inline float3 hlgScene(float3 code) {
    const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
    return select((exp((code - c) / a) + b) / 12.0, code * code / 3.0, code <= 0.5);
}

/// R'G'B' to linear light in the frame's own primaries, like `FrameColour.decode` in CamCore.
static inline float3 frameLinear(float3 code, constant FrameDecode &decode) {
    if (decode.transfer == 0) { return appleLogDecode(code); }
    float3 v = max(code, 0.0);
    if (decode.transfer == 1) {
        return select(pow((v + 0.055) / 1.055, float3(2.4)), v / 12.92, v <= 0.04045);
    }
    if (decode.transfer == 2) {
        return select(pow((v + 0.099) / 1.099, float3(1.0 / 0.45)), v / 4.5, v < 0.081);
    }
    return hlgScene(v) / hlgScene(float3(0.75));   // the 75% signal becomes 1.0
}

/// The same pixel as Apple Log 2 codes. Frames that are Log 2 stay exactly as they came.
static inline float3 log2Codes(float3 code, float3 linear, constant FrameDecode &decode) {
    if (decode.isLog2 != 0) { return code; }
    return appleLogEncode(decode.toWideGamut * linear);
}

/// `viewShoulder` in CamCore: unchanged up to 0.6, then a soft shoulder.
static inline float viewShoulder(float luma) {
    float over = max(luma - 0.6, 0.0);
    return min(luma, 0.6) + 0.4 * over / (over + 0.4);
}

/// The normal view: linear Display P3 in and out. All channels are scaled alike, so the hue stays.
static inline float3 normalView(float3 p3) {
    float luma = dot(p3, float3(0.2290, 0.6917, 0.0793));
    float scale = luma > 0.6 ? viewShoulder(luma) / luma : 1.0;
    return clamp(p3 * scale, 0.0, 1.0);
}

/// The sRGB curve, which Display P3 uses too.
static inline float3 displayEncode(float3 linear) {
    return select(1.055 * pow(max(linear, 0.0031308), float3(1.0 / 2.4)) - 0.055, linear * 12.92, linear <= 0.0031308);
}

#endif
