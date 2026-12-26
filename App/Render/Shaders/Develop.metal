#include "PreviewColour.h"

/// Same memory as `DevelopUniforms` in Swift.
struct DevelopUniforms {
    float3x3 toP3;          // linear Rec.2020 to linear Display P3
    uint firstSourceRow;
    uint firstRow;          // of the finished picture
    uint rows;
    uint isNormalView;      // 1: `source` is the photo itself in Rec.2020, 0: a strip with a look, already in P3
};

/// Writes one strip into its rows of the finished 10-bit picture, with the Display P3 curve.
kernel void developFinish(texture2d<float, access::read> source [[texture(0)]],
                          texture2d<float, access::write> picture [[texture(1)]],
                          constant DevelopUniforms &u [[buffer(0)]],
                          uint2 place [[thread_position_in_grid]]) {
    if (place.x >= picture.get_width() || place.y >= u.rows) { return; }
    float3 linear = source.read(uint2(place.x, place.y + u.firstSourceRow)).rgb;
    float3 p3 = u.isNormalView != 0 ? normalView(u.toP3 * linear) : clamp(linear, 0.0, 1.0);
    picture.write(float4(displayEncode(p3), 1.0), uint2(place.x, place.y + u.firstRow));
}
