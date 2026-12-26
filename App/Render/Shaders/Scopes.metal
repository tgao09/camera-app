#include "PreviewColour.h"

// Counts the Log codes of a frame for the histogram. `CodeHistogram.bin(ofCode:)` in CamCore is the reference.
// Each threadgroup counts on its own first. In a flat picture all pixels want the same bin, and one shared bin for
// the whole GPU would make them queue.

constant static constexpr int binCount = 256;
constant static constexpr uint groupSide = 16;       // 16 x 16 threads, so that every thread owns one bin of each channel
constant static constexpr uint samplesPerThread = 8; // in each direction
constant static constexpr uint pixelStep = 4;        // every fourth pixel of every fourth row

[[max_total_threads_per_threadgroup(256)]]
kernel void scopesHistogram(texture2d<float, access::read> luma [[texture(0)]],
                            texture2d<float, access::read> chroma [[texture(1)]],
                            constant FrameDecode &decode [[buffer(0)]],
                            device atomic_uint *bins [[buffer(1)]],
                            uint2 position [[thread_position_in_grid]],
                            uint2 threadInGroup [[thread_position_in_threadgroup]]) {
    threadgroup atomic_uint counted[3 * binCount];
    uint own = threadInGroup.y * groupSide + threadInGroup.x;
    for (int channel = 0; channel < 3; channel++) {
        atomic_store_explicit(&counted[own + uint(channel * binCount)], 0u, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    uint2 size = uint2(luma.get_width(), luma.get_height());
    uint2 chromaSize = uint2(chroma.get_width(), chroma.get_height());
    for (uint y = 0; y < samplesPerThread; y++) {
        for (uint x = 0; x < samplesPerThread; x++) {
            uint2 at = (position * samplesPerThread + uint2(x, y)) * pixelStep;
            if (at.x >= size.x || at.y >= size.y) { continue; }
            float3 code = frameCodes(luma.read(at).r, chroma.read(at * chromaSize / size).rg, decode);
            if (decode.isLog2 == 0) { code = log2Codes(code, frameLinear(code, decode), decode); }
            int3 bin = int3(clamp(code * float(binCount) + 0.01, 0.0, float(binCount - 1)));
            atomic_fetch_add_explicit(&counted[bin.r], 1u, memory_order_relaxed);
            atomic_fetch_add_explicit(&counted[binCount + bin.g], 1u, memory_order_relaxed);
            atomic_fetch_add_explicit(&counted[2 * binCount + bin.b], 1u, memory_order_relaxed);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (int channel = 0; channel < 3; channel++) {
        uint index = own + uint(channel * binCount);
        uint count = atomic_load_explicit(&counted[index], memory_order_relaxed);
        if (count > 0) { atomic_fetch_add_explicit(&bins[index], count, memory_order_relaxed); }
    }
}
