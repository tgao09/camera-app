#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut fullscreenVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv * 2.0 - 1.0, 0.0, 1.0), uv };
}

fragment float4 gradientFragment(VertexOut in [[stage_in]]) {
    return float4(in.uv.x * 0.6, 0.2, in.uv.y * 0.8, 1.0);
}
