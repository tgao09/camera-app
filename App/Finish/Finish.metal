#include <metal_stdlib>
using namespace metal;

/// Same memory as `FinishUniforms` in Swift. The formulas are those of `FinishColour` in CamCore.
struct FinishUniforms {
    float3x3 p3To709;
    uint2 origin;           // the first pixel of the crop
    uint2 size;             // of the finished picture
    float power;            // 1 / gamma
    float softStart;
    uint chromaRows;        // rows of the picture for one of chroma: 1 for 4:2:2, 2 for 4:2:0
    uint padding;
};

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
    float y = finishLumaOf(finishCodes(look.read(u.origin + place).rgb, u));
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
            sum += finishCodes(look.read(u.origin + uint2(x, y)).rgb, u) * (side == 0 ? 0.5 : 0.25);
        }
    }
    float3 codes = sum / float(u.chromaRows);
    float y = finishLumaOf(codes);
    float2 value = 512.0 + 896.0 * float2((codes.b - y) / 1.8556, (codes.r - y) / 1.5748);
    chroma.write(float4(tenBits(value), 0.0, 1.0), place);
}
