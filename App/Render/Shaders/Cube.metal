#include "CubeColour.h"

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
