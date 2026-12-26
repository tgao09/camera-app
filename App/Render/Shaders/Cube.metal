#include "PreviewColour.h"

/// Same memory as `CubeUniforms` in Swift.
struct CubeUniforms {
    FrameDecode decode;
    float3x3 p3To709;
    float3x3 rec709ToP3;
    float3 domainMin;
    float3 domainScale;         // 1 / (max - min)
    float strength;
    uint input;                 // 0 Apple Log 2, 1 Apple Log, 2 Rec.709
    uint size;                  // points along each side of the table
    uint firstRow;              // of the photo, for a strip
};

/// Tetrahedral interpolation, like `CubeFile.sample` in CamCore. Input outside the domain is held at its edge.
static float3 cubeSample(float3 value, texture3d<float, access::read> table, constant CubeUniforms &u) {
    float3 place = saturate((value - u.domainMin) * u.domainScale) * float(u.size - 1);
    uint3 cell = min(uint3(place), uint3(u.size - 2));
    float3 f = place - float3(cell);
    // Walk from the near corner to the far one, along the axis with the largest fraction first.
    uint3 first, second;
    float3 steps;               // the fractions, largest first
    if (f.x >= f.y) {
        if (f.y >= f.z)      { first = uint3(1, 0, 0); second = uint3(1, 1, 0); steps = f.xyz; }
        else if (f.x >= f.z) { first = uint3(1, 0, 0); second = uint3(1, 0, 1); steps = f.xzy; }
        else                 { first = uint3(0, 0, 1); second = uint3(1, 0, 1); steps = f.zxy; }
    } else {
        if (f.x >= f.z)      { first = uint3(0, 1, 0); second = uint3(1, 1, 0); steps = f.yxz; }
        else if (f.y >= f.z) { first = uint3(0, 1, 0); second = uint3(0, 1, 1); steps = f.yzx; }
        else                 { first = uint3(0, 0, 1); second = uint3(0, 1, 1); steps = f.zyx; }
    }
    return table.read(cell).rgb * (1.0 - steps.x)
        + table.read(cell + first).rgb * (steps.x - steps.y)
        + table.read(cell + second).rgb * (steps.y - steps.z)
        + table.read(cell + uint3(1)).rgb * steps.z;
}

/// `CubeLook.apply` in CamCore: linear Display P3. `linear` is in the primaries of the frame.
static float3 cubeLook(float3 code, float3 linear, texture3d<float, access::read> table, constant CubeUniforms &u) {
    float3 p3 = u.decode.toP3 * linear;
    float3 value;
    if (u.input == 0) {
        value = log2Codes(code, linear, u.decode);
    } else if (u.input == 1) {
        value = appleLogEncode(u.decode.toRec2020 * linear);
    } else {
        // Not `normalView`, which cuts off what lies outside P3 and would shift those colors in Rec.709.
        float luma = dot(p3, float3(0.2290, 0.6917, 0.0793));
        float3 view = luma > 0.6 ? p3 * (viewShoulder(luma) / luma) : p3;
        value = pow(saturate(u.p3To709 * view), float3(1.0 / 2.4));
    }
    float3 out = pow(saturate(cubeSample(value, table, u)), float3(2.4));
    return mix(normalView(p3), u.rec709ToP3 * out, u.strength);
}

/// One camera frame, scaled to the size of `output`.
kernel void cubeLive(texture2d<float> luma [[texture(0)]],
                     texture2d<float> chroma [[texture(1)]],
                     texture3d<float, access::read> table [[texture(2)]],
                     texture2d<float, access::write> output [[texture(3)]],
                     constant CubeUniforms &u [[buffer(0)]],
                     uint2 place [[thread_position_in_grid]]) {
    uint2 size = uint2(output.get_width(), output.get_height());
    if (any(place >= size)) { return; }
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(place) + 0.5) / float2(size);
    float3 code = frameCodes(luma.sample(linearSampler, uv, level(0.0)).r,
                             chroma.sample(linearSampler, uv, level(0.0)).rg, u.decode);
    output.write(float4(cubeLook(code, frameLinear(code, u.decode), table, u), 1.0), place);
}

/// Some rows of a photo in linear Rec.2020, pixel by pixel.
kernel void cubeStill(texture2d<float, access::read> input [[texture(0)]],
                      texture3d<float, access::read> table [[texture(2)]],
                      texture2d<float, access::write> output [[texture(3)]],
                      constant CubeUniforms &u [[buffer(0)]],
                      uint2 place [[thread_position_in_grid]]) {
    if (place.x >= output.get_width() || place.y >= output.get_height()) { return; }
    float3 linear = input.read(uint2(place.x, place.y + u.firstRow)).rgb;
    output.write(float4(cubeLook(float3(0.0), linear, table, u), 1.0), place);
}
