#include "../Render/Shaders/PreviewColour.h"
using namespace metal;

/// Same memory as `FinishUniforms` in Swift. The formulas are those of `FinishColour` in CamCore.
struct FinishUniforms {
    float3x3 p3To709;       // for a Log 2 file: linear Rec.2020 to Apple's wide gamut
    uint2 origin;           // the first pixel of the crop
    uint2 size;             // of the finished picture
    float power;            // 1 / gamma
    float softStart;
    uint chromaRows;        // rows of the picture for one of chroma: 1 for 4:2:2, 2 for 4:2:0
    uint isMoved;           // gate weave: the next two count
    float2 shift;           // in pixels, where the picture has gone
    float shrink;           // 1 / zoom
    float padding;
};

/// The weights of a sharp cubic (Catmull-Rom) for the four pixels around `f`, which counts from the second one.
static float4 cubicWeights(float f) {
    return float4(((-0.5 * f + 1.0) * f - 0.5) * f, (1.5 * f - 2.5) * f * f + 1.0,
                  ((-1.5 * f + 2.0) * f + 0.5) * f, (0.5 * f - 0.5) * f * f);
}

/// The look at one pixel of the finished picture. With gate weave it lies between pixels. A linear mix would make the
/// picture softer and sharper again as it moves, so this takes 16 of them.
static float3 finishLight(texture2d<float, access::read> look, uint2 place, constant FinishUniforms &u) {
    if (u.isMoved == 0) { return look.read(u.origin + place).rgb; }
    float2 middle = float2(u.size) * 0.5;
    float2 from = float2(u.origin) + middle + (float2(place) + 0.5 - middle - u.shift) * u.shrink - 0.5;
    float2 corner = floor(from);
    float4 across = cubicWeights(from.x - corner.x), down = cubicWeights(from.y - corner.y);
    int2 last = int2(int(look.get_width()), int(look.get_height())) - 1;
    float3 sum = float3(0.0), low = float3(1.0e6), high = float3(-1.0e6);
    for (int row = 0; row < 4; row++) {
        for (int column = 0; column < 4; column++) {
            int2 at = clamp(int2(corner) + int2(column - 1, row - 1), int2(0), last);
            float3 light = look.read(uint2(at)).rgb;
            sum += light * (across[column] * down[row]);
            if ((row == 1 || row == 2) && (column == 1 || column == 2)) {
                low = min(low, light);
                high = max(high, light);
            }
        }
    }
    // Without this, a lamp in the dark gets a black rim.
    return clamp(sum, low, high);
}

/// Linear Display P3 to the codes of a Rec.709 file. A color that is too vivid moves towards its own grey.
static float3 finishCodes(float3 light, constant FinishUniforms &u) {
    float3 c = u.p3To709 * clamp(light, 0.0, 1.0);
    float grey = dot(c, float3(0.2126, 0.7152, 0.0722));
    if (grey <= 0.0) { return float3(0.0); }
    if (grey >= 1.0) { return float3(1.0); }
    float reach = max((max(c.r, max(c.g, c.b)) - grey) / (1.0 - grey), (grey - min(c.r, min(c.g, c.b))) / grey);
    if (reach > u.softStart) {
        float over = reach - u.softStart, room = 1.0 - u.softStart;
        c = grey + (c - grey) * ((u.softStart + room * over / (over + room)) / reach);
    }
    return pow(clamp(c, 0.0, 1.0), float3(u.power));
}

static float finishLumaOf(float3 codes) { return dot(codes, float3(0.2126, 0.7152, 0.0722)); }

/// Apple keeps 10 bits in the high bits of 16.
static float2 tenBits(float2 value) { return round(value) * 64.0 / 65535.0; }

kernel void finishLuma(texture2d<float, access::read> look [[texture(0)]],
                       texture2d<float, access::write> luma [[texture(1)]],
                       constant FinishUniforms &u [[buffer(0)]],
                       uint2 place [[thread_position_in_grid]]) {
    if (any(place >= u.size)) { return; }
    float y = finishLumaOf(finishCodes(finishLight(look, place, u), u));
    luma.write(float4(tenBits(float2(64.0 + 876.0 * y, 0.0)).x, 0.0, 0.0, 1.0), place);
}

/// Chroma sits on the left one of its two pixels, so that one counts double and both neighbors once.
kernel void finishChroma(texture2d<float, access::read> look [[texture(0)]],
                         texture2d<float, access::write> chroma [[texture(1)]],
                         constant FinishUniforms &u [[buffer(0)]],
                         uint2 place [[thread_position_in_grid]]) {
    if (any(place >= uint2(chroma.get_width(), chroma.get_height()))) { return; }
    float3 sum = float3(0.0);
    int column = int(place.x) * 2;
    for (uint row = 0; row < u.chromaRows; row++) {
        uint y = min(place.y * u.chromaRows + row, u.size.y - 1);
        for (int side = -1; side <= 1; side++) {
            uint x = uint(clamp(column + side, 0, int(u.size.x) - 1));
            sum += finishCodes(finishLight(look, uint2(x, y), u), u) * (side == 0 ? 0.5 : 0.25);
        }
    }
    float3 codes = sum / float(u.chromaRows);
    float y = finishLumaOf(codes);
    float2 value = 512.0 + 896.0 * float2((codes.b - y) / 1.8556, (codes.r - y) / 1.5748);
    chroma.write(float4(tenBits(value), 0.0, 1.0), place);
}

// MARK: Files that stay Apple Log 2. The light is linear Rec.2020, as `encodeLight` leaves it.

static float3 finishLogCodes(float3 light, constant FinishUniforms &u) { return appleLogEncode(u.p3To709 * light); }

static float finishLogLumaOf(float3 codes) { return dot(codes, float3(0.2627, 0.6780, 0.0593)); }

kernel void finishLogLuma(texture2d<float, access::read> light [[texture(0)]],
                          texture2d<float, access::write> luma [[texture(1)]],
                          constant FinishUniforms &u [[buffer(0)]],
                          uint2 place [[thread_position_in_grid]]) {
    if (any(place >= u.size)) { return; }
    float y = finishLogLumaOf(finishLogCodes(light.read(u.origin + place).rgb, u));
    luma.write(float4(tenBits(float2(clamp(64.0 + 876.0 * y, 4.0, 1019.0), 0.0)).x, 0.0, 0.0, 1.0), place);
}

/// Only the pixel that chroma sits on. An average would make the colors a little softer than in the take.
kernel void finishLogChroma(texture2d<float, access::read> light [[texture(0)]],
                            texture2d<float, access::write> chroma [[texture(1)]],
                            constant FinishUniforms &u [[buffer(0)]],
                            uint2 place [[thread_position_in_grid]]) {
    if (any(place >= uint2(chroma.get_width(), chroma.get_height()))) { return; }
    float3 codes = float3(0.0);
    for (uint row = 0; row < u.chromaRows; row++) {
        uint2 at = min(uint2(place.x * 2, place.y * u.chromaRows + row), u.size - 1);
        codes += finishLogCodes(light.read(u.origin + at).rgb, u);
    }
    codes /= float(u.chromaRows);
    float y = finishLogLumaOf(codes);
    float2 value = clamp(512.0 + 896.0 * float2((codes.b - y) / 1.8814, (codes.r - y) / 1.4746), 4.0, 1019.0);
    chroma.write(float4(tenBits(value), 0.0, 1.0), place);
}
