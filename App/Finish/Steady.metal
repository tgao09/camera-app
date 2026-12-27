#include <metal_stdlib>
using namespace metal;

/// Same memory as `SteadyUniforms` in Swift.
struct SteadyUniforms {
    float2 turn;            // cosine and sine, both times the growth
    float2 move;            // in widths
    float height;           // of the picture, in widths
    float chromaOffset;     // where chroma sits beside the middle of its pixel, in widths
    float straighten;       // how much the lens bent lines outward, `SteadyPlan.straightened`
    float padding;
};

/// The weights of a sharp cubic (Catmull-Rom) for the four pixels around `f`, which counts from the second one.
static float4 steadyWeights(float f) {
    return float4(((-0.5 * f + 1.0) * f - 0.5) * f, (1.5 * f - 2.5) * f * f + 1.0,
                  ((-1.5 * f + 2.0) * f + 0.5) * f, (0.5 * f - 0.5) * f * f);
}

/// Takes one plane of a recorded frame from where `SteadyPlan` says. It works on the codes of the file, before any look, so
/// that grain and vignette stay where they belong.
kernel void steadyPlane(texture2d<float, access::read> input [[texture(0)]],
                        texture2d<float, access::write> output [[texture(1)]],
                        constant SteadyUniforms &u [[buffer(0)]],
                        uint2 place [[thread_position_in_grid]]) {
    float2 size = float2(output.get_width(), output.get_height());
    if (any(float2(place) >= size)) { return; }
    float2 widths = float2(1.0, u.height);
    float2 to = ((float2(place) + 0.5) / size - 0.5) * widths + float2(u.chromaOffset, 0.0);
    float2 from = float2(u.turn.x * to.x - u.turn.y * to.y, u.turn.y * to.x + u.turn.x * to.y) + u.move;
    // The lens bends around its own middle, so this comes after the movement.
    from *= 1.0 - u.straighten * dot(from, from);
    float2 at = ((from - float2(u.chromaOffset, 0.0)) / widths + 0.5) * size - 0.5;
    float2 corner = floor(at);
    float4 across = steadyWeights(at.x - corner.x), down = steadyWeights(at.y - corner.y);
    int2 last = int2(size) - 1;
    float2 sum = float2(0.0), low = float2(1.0e6), high = float2(-1.0e6);
    for (int row = 0; row < 4; row++) {
        for (int column = 0; column < 4; column++) {
            float2 code = input.read(uint2(clamp(int2(corner) + int2(column - 1, row - 1), int2(0), last))).rg;
            sum += code * (across[column] * down[row]);
            if ((row == 1 || row == 2) && (column == 1 || column == 2)) {
                low = min(low, code);
                high = max(high, code);
            }
        }
    }
    // Without this, a lamp in the dark gets a black rim.
    output.write(float4(clamp(sum, low, high), 0.0, 1.0), place);
}
