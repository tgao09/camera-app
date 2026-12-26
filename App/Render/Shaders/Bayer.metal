#include <metal_stdlib>
using namespace metal;

// Develops packed 12-bit Bayer frames into Apple Log 2 planes. `BayerReference` in CamCore defines the result, and
// both must agree within one 10-bit code. Everything runs in float: with the demosaic
// in half, a picture of pure noise came out up to two codes off, because its subtractions leave few exact bits.

struct BayerUniforms {              // the same layout as BayerUniforms in BayerDeveloper.swift
    float4 toLog[3];                // rows of camera to AWG, times the exposure. w is unused
    float4 gains;                   // red, green, blue. Each already divided by white - black
    float black;
    uint width;                     // of the raw frame
    uint height;
    uint wordsPerRow;
    uint2 red;                      // where the red site sits in each 2 x 2 group
    uint2 padding;
};

constant bool halvesRows [[function_constant(0)]];   // 4:2:0 instead of 4:2:2
constant bool isMIPI [[function_constant(1)]];       // BayerPacking.mipi

static inline int mirrored(int i, int count) {
    return i < 0 ? -i : (i >= count ? 2 * count - 2 - i : i);
}

/// Two samples from three bytes.
static inline uint2 unpackPair(uint bytes) {
    if (isMIPI) {
        return uint2((bytes & 0xFF) << 4 | ((bytes >> 16) & 0xF), ((bytes >> 8) & 0xFF) << 4 | ((bytes >> 20) & 0xF));
    }
    return uint2(bytes & 0xFFF, (bytes >> 12) & 0xFFF);
}

/// The four pairs of a group of eight samples.
static inline uint pairBytes(uint3 w, int pair) {
    switch (pair) {
        case 0: return w.x & 0xFFFFFF;
        case 1: return (w.x >> 24) | ((w.y & 0xFFFF) << 8);
        case 2: return (w.y >> 16) | ((w.z & 0xFF) << 16);
        default: return w.z >> 8;
    }
}

static inline uint3 sampleGroup(device const uint *words, constant BayerUniforms &u, int x, int row) {
    uint at = uint(row) * u.wordsPerRow + uint(x) * 3;
    return uint3(words[at], words[at + 1], words[at + 2]);
}

/// 0 red, 1 green, 2 blue.
static inline int siteColour(int x, int y, constant BayerUniforms &u) {
    bool redColumn = ((uint(x) ^ u.red.x) & 1) == 0;
    bool redRow = ((uint(y) ^ u.red.y) & 1) == 0;
    return redColumn == redRow ? (redRow ? 0 : 2) : 1;
}

static inline float balanced(uint raw, int colour, constant BayerUniforms &u) {
    return min(1.0f, (float(raw) - u.black) * u.gains[colour]);
}

static inline float3 logCodes(float3 camera, constant BayerUniforms &u) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    float3 clipped = min(camera, 1.0f);          // the demosaic can overshoot next to a bright edge
    float3 x = float3(dot(u.toLog[0].xyz, clipped), dot(u.toLog[1].xyz, clipped), dot(u.toLog[2].xyz, clipped));
    float3 over = max(x - r0, 0.0f);             // the toe is 0 at r0 and below
    float3 toe = c * over * over;
    float3 body = gamma * log2(max(x, rt) + beta) + delta;
    return min(select(body, toe, x < rt), 1.0f);
}

/// Luma, blue difference, red difference, with the BT.2020 matrix.
static inline float3 weigh(float3 p) {
    float y = dot(p, float3(0.2627f, 0.6780f, 0.0593f));
    return float3(y, (p.z - y) / 1.8814f, (p.x - y) / 1.4746f);
}

/// A whole 10-bit code in the high bits of a 16-bit texture.
static inline float stored(float code) { return floor(code + 0.5f) * 64.0f / 65535.0f; }

/// Writes 2 rows of N pixels. `p` starts one pixel to the left of the block, which the chroma filter needs.
template <int N>
static inline void writeBlock(thread const float3 (&p)[2][N + 1], uint2 origin,
                              texture2d<float, access::write> luma, texture2d<float, access::write> chroma) {
    for (int row = 0; row < 2; row++) {
        for (int x = 0; x < N; x++) {
            luma.write(float4(stored(64.0f + 876.0f * p[row][x + 1].x)), origin + uint2(x, row));
        }
    }
    for (int x = 0; x < N; x += 2) {
        float2 rows[2];
        for (int row = 0; row < 2; row++) {
            rows[row] = 0.25f * p[row][x].yz + 0.5f * p[row][x + 1].yz + 0.25f * p[row][x + 2].yz;
        }
        uint2 at = uint2((origin.x + x) / 2, origin.y);
        if (halvesRows) {
            float2 both = 0.5f * (rows[0] + rows[1]);
            chroma.write(float4(stored(512.0f + 896.0f * both.x), stored(512.0f + 896.0f * both.y), 0, 0),
                         uint2(at.x, origin.y / 2));
        } else {
            for (int row = 0; row < 2; row++) {
                chroma.write(float4(stored(512.0f + 896.0f * rows[row].x), stored(512.0f + 896.0f * rows[row].y), 0, 0),
                             at + uint2(0, row));
            }
        }
    }
}

/// Full size. One thread makes 8 x 2 pixels.
kernel void bayerDevelop(device const uint *words [[buffer(0)]],
                         constant BayerUniforms &u [[buffer(1)]],
                         texture2d<float, access::write> luma [[texture(0)]],
                         texture2d<float, access::write> chroma [[texture(1)]],
                         uint2 block [[thread_position_in_grid]]) {
    const int width = int(u.width), height = int(u.height);
    const int left = int(block.x) * 8, top = int(block.y) * 2;
    if (left >= width || top >= height) { return; }

    // The filters reach two sites out, and one more on the left for the extra chroma column: columns -3...9, rows -2...3.
    float s[6][13];
    for (int row = 0; row < 6; row++) {
        const int y = mirrored(top + row - 2, height);
        uint raw[13];
        const uint3 own = sampleGroup(words, u, int(block.x), y);
        for (int pair = 0; pair < 4; pair++) {
            const uint2 two = unpackPair(pairBytes(own, pair));
            raw[3 + pair * 2] = two.x;
            raw[4 + pair * 2] = two.y;
        }
        if (left > 0) {
            const uint3 before = sampleGroup(words, u, int(block.x) - 1, y);
            const uint2 last = unpackPair(pairBytes(before, 3));
            raw[0] = unpackPair(pairBytes(before, 2)).y;
            raw[1] = last.x;
            raw[2] = last.y;
        } else {
            raw[0] = raw[6];                     // site -3 is site 3, and so on
            raw[1] = raw[5];
            raw[2] = raw[4];
        }
        if (left + 8 < width) {
            const uint2 next = unpackPair(pairBytes(sampleGroup(words, u, int(block.x) + 1, y), 0));
            raw[11] = next.x;
            raw[12] = next.y;
        } else {
            raw[11] = raw[9];                    // site 8 is site 6
            raw[12] = raw[8];
        }
        // Blocks start on even places, so the place inside the block gives the colour.
        for (int i = 0; i < 13; i++) { s[row][i] = balanced(raw[i], siteColour(i + 1, row, u), u); }
    }

    // Malvar, He and Cutler's filters, as `malvar` in CamCore.
    float3 p[2][9];
    for (int row = 0; row < 2; row++) {
        for (int i = 0; i < 9; i++) {
            const int y = row + 2, x = i + 2;
            const float centre = s[y][x];
            const float sides = s[y][x - 1] + s[y][x + 1], ends = s[y - 1][x] + s[y + 1][x];
            const float farSides = s[y][x - 2] + s[y][x + 2], farEnds = s[y - 2][x] + s[y + 2][x];
            const float diagonal = s[y - 1][x - 1] + s[y - 1][x + 1] + s[y + 1][x - 1] + s[y + 1][x + 1];
            const int colour = siteColour(x + 1, y, u);
            float3 camera;
            if (colour == 1) {
                const float alongRow = (5 * centre + 4 * sides - diagonal - farSides + 0.5f * farEnds) / 8;
                const float alongColumn = (5 * centre + 4 * ends - diagonal - farEnds + 0.5f * farSides) / 8;
                const bool rowIsRed = siteColour(x + 2, y, u) == 0;
                camera = rowIsRed ? float3(alongRow, centre, alongColumn) : float3(alongColumn, centre, alongRow);
            } else {
                const float far = farSides + farEnds;
                const float green = (4 * centre + 2 * (sides + ends) - far) / 8;
                const float opposite = (6 * centre + 2 * diagonal - 1.5f * far) / 8;
                camera = colour == 0 ? float3(centre, green, opposite) : float3(opposite, green, centre);
            }
            p[row][i] = weigh(logCodes(camera, u));
        }
    }
    writeBlock<8>(p, uint2(left, top), luma, chroma);
}

/// Half the width and height. Each 2 x 2 group of sites is one pixel, and one thread makes 4 x 2 of them.
kernel void bayerDevelopQuarter(device const uint *words [[buffer(0)]],
                                constant BayerUniforms &u [[buffer(1)]],
                                texture2d<float, access::write> luma [[texture(0)]],
                                texture2d<float, access::write> chroma [[texture(1)]],
                                uint2 block [[thread_position_in_grid]]) {
    const int left = int(block.x) * 8, top = int(block.y) * 4;
    if (left >= int(u.width) || top >= int(u.height)) { return; }

    float3 p[2][5];
    for (int row = 0; row < 2; row++) {
        float3 sums[5];
        for (int i = 0; i < 5; i++) { sums[i] = float3(0.0f); }
        for (int line = 0; line < 2; line++) {
            const int y = top + row * 2 + line;
            const uint3 own = sampleGroup(words, u, int(block.x), y);
            for (int i = 0; i < 5; i++) {
                uint2 two;
                if (i > 0) {
                    two = unpackPair(pairBytes(own, i - 1));
                } else if (left > 0) {
                    two = unpackPair(pairBytes(sampleGroup(words, u, int(block.x) - 1, y), 3));
                } else {
                    two = unpackPair(pairBytes(own, 1));      // pixel -1 is pixel 1
                }
                const int first = siteColour(0, line, u), second = siteColour(1, line, u);
                sums[i][first] += balanced(two.x, first, u);
                sums[i][second] += balanced(two.y, second, u);
            }
        }
        for (int i = 0; i < 5; i++) { p[row][i] = weigh(logCodes(sums[i] * float3(1.0f, 0.5f, 1.0f), u)); }
    }
    writeBlock<4>(p, uint2(left / 2, top / 2), luma, chroma);
}
