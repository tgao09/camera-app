// Writes the film looks as .cube files, with the film engine itself. Built and run by scripts/bake-looks.sh.
//
// In:  R'G'B' codes of Apple Log 2 (Apple Wide Gamut). Out: Rec.709, gamma 2.4, what CubeRenderer expects.
// A LUT has no neighbouring pixels, so grain, halation and blur are off.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "film/capi/film_capi.h"

namespace {

constexpr int kSize = 33;
// One pixel for each point of the grid.
constexpr uint32_t kWidth = 297, kHeight = 121;
static_assert(kWidth * kHeight == kSize * kSize * kSize);

struct Look {
    const char* id;
    const char* stock;
    const char* print;
    ff_medium_kind_t medium;
    float less_colour = 0, shadows = 0;     // FilmTone: 1 - saturation, and shadows
};

// The same nine as App/Resources/looks.json.
constexpr Look kLooks[] = {
    {"film.day250.print83", "vision250d", "vision2383", FF_MEDIUM_TRANSMISSION_PRINT},
    {"film.night500.print83", "vision500t", "vision2383", FF_MEDIUM_TRANSMISSION_PRINT},
    {"film.portrait400.print83", "portra400", "vision2383", FF_MEDIUM_TRANSMISSION_PRINT},
    {"film.soft100.print83", "reala100", "vision2383", FF_MEDIUM_TRANSMISSION_PRINT, 0.5f, 0.35f},
    {"film.gold200.print83", "gold200", "vision2383", FF_MEDIUM_TRANSMISSION_PRINT},
    {"film.glow800.print83", "cinestill800t", "vision2383", FF_MEDIUM_TRANSMISSION_PRINT},
    {"film.slide50", "velvia50", nullptr, FF_MEDIUM_DIRECT_VIEW},
    {"film.slide64", "kodachrome64", nullptr, FF_MEDIUM_DIRECT_VIEW},
    {"film.mono400", "trix400", "vc_bw_multigrade", FF_MEDIUM_REFLECTION_PAPER_VC},
};

void check(ff_status_t status, const char* call) {
    if (status == FF_OK) return;
    const char* message = ff_last_error_message();
    std::fprintf(stderr, "%s: %s\n", call, message ? message : "no message");
    std::exit(1);
}

// The numbers of AppleLog and Gamut.awgTo2020 in CamCore.
double decode(double code) {
    constexpr double r0 = -0.05641088, c = 47.28711236, beta = 0.00964052, gamma = 0.08550479, delta = 0.69336945;
    constexpr double pt = c * (0.01 - r0) * (0.01 - r0);
    return std::max(0.0, code < pt ? std::sqrt(code / c) + r0 : std::exp2((code - delta) / gamma) - beta);
}

double encode(float light) { return std::pow(std::clamp(double(light), 0.0, 1.0), 1 / 2.4); }

std::vector<float> grid(bool reversed) {
    constexpr double m[9] = {1.0281009, 0.0989788, -0.1270798, 0.0025203, 1.1708496, -0.1733700,
                             -0.0220876, -0.0640504, 1.0861380};
    std::vector<float> pixels(size_t(kWidth) * kHeight * 4);
    const int count = int(kWidth * kHeight);
    for (int i = 0; i < count; ++i) {
        const int point = reversed ? count - 1 - i : i;
        const double r = decode(double(point % kSize) / (kSize - 1));
        const double g = decode(double(point / kSize % kSize) / (kSize - 1));
        const double b = decode(double(point / kSize / kSize) / (kSize - 1));
        for (int k = 0; k < 3; ++k) {
            pixels[size_t(i) * 4 + k] = float(std::max(0.0, m[k * 3] * r + m[k * 3 + 1] * g + m[k * 3 + 2] * b));
        }
        pixels[size_t(i) * 4 + 3] = 1;
    }
    return pixels;
}

std::vector<float> render(ff_context_t context, ff_session_stream_t session, const ff_stream_desc_t& settings,
                          bool reversed) {
    std::vector<float> pixels = grid(reversed);
    ff_host_buffer_view_t view{};
    view.data = pixels.data();
    view.width = kWidth;
    view.height = kHeight;
    view.pixel_format = FF_FMT_RGBA32_FLOAT;
    ff_surface_t input = nullptr, output = nullptr;
    check(ff_surface_upload_host(context, &view, &input), "upload");
    check(ff_surface_create(context, kWidth, kHeight, FF_FMT_RGBA32_FLOAT,
                            FF_USAGE_RENDER_TARGET | FF_USAGE_SAMPLED | FF_USAGE_COPY_SRC, &output), "create output");
    check(ff_stream_render(session, input, &settings, output, nullptr), "render");
    check(ff_surface_readback_host(context, output, &view), "read back");
    ff_surface_destroy(context, input);
    ff_surface_destroy(context, output);
    return pixels;
}

void bake(ff_context_t context, const Look& look, const std::string& folder) {
    ff_stream_desc_t s;
    ff_stream_desc_init_default(&s);
    s.stock_id = look.stock;
    s.print_id = look.print;
    s.medium = look.medium;
    s.display_gamut = FF_GAMUT_SRGB;       // the same primaries as Rec.709
    s.display_transfer = FF_TRANSFER_LINEAR;
    s.print_tone_mode = FF_PRINT_TONE_FIXED;
    s.delivery_intent = FF_DELIVERY_SDR_BOUNDED;
    s.enable_temporal_stats = 0;
    s.enable_grain = 0;
    s.enable_halation = 0;
    s.enable_mtf = 0;
    s.scene_saturation_offset = -look.less_colour;
    s.scene_shadows = look.shadows;
    // So large that what spreads inside the film stays within one pixel.
    s.gate_width_mm = 24900;
    s.gate_height_mm = s.gate_width_mm * kHeight / kWidth;

    ff_session_stream_t session = nullptr;
    check(ff_session_stream_create(context, &session), "create session");
    check(ff_stream_prepare(session, kWidth, kHeight, FF_FMT_RGBA32_FLOAT, &s), look.id);
    const std::vector<float> pixels = render(context, session, s, false), backwards = render(context, session, s, true);
    ff_session_stream_destroy(session);

    // Other neighbours must not change a pixel, or this isn't a LUT. The engine rounds a little
    // on the way: Gold 200 has a point that moves by 0.005, the others stay below 0.001.
    const size_t count = size_t(kWidth) * kHeight;
    double worst = 0;
    for (size_t i = 0; i < count; ++i) {
        for (int k = 0; k < 3; ++k) {
            worst = std::max(worst, std::fabs(encode(pixels[i * 4 + k]) - encode(backwards[(count - 1 - i) * 4 + k])));
        }
    }
    if (worst > 0.01) {
        std::fprintf(stderr, "%s: a point changes by %.4f with other neighbours\n", look.id, worst);
        std::exit(1);
    }

    const std::string path = folder + "/" + look.id + ".cube";
    FILE* file = std::fopen(path.c_str(), "w");
    if (!file) {
        std::perror(path.c_str());
        std::exit(1);
    }
    std::fprintf(file, "TITLE \"%s\"\nLUT_3D_SIZE %d\n", look.id, kSize);
    for (size_t i = 0; i < count; ++i) {
        const float* pixel = &pixels[i * 4];
        std::fprintf(file, "%.4f %.4f %.4f\n", encode(pixel[0]), encode(pixel[1]), encode(pixel[2]));
    }
    if (std::fclose(file) != 0) {
        std::perror(path.c_str());
        std::exit(1);
    }
    std::printf("%s, neighbours change it by %.4f\n", path.c_str(), worst);
}

}  // namespace

int main(int count, char** arguments) {
    if (count < 3) {
        std::fprintf(stderr, "usage: bake_looks <build folder of the engine> <output folder> [look id ...]\n");
        return 2;
    }
    const std::string build = arguments[1];
    const std::string shaders = build + "/shaders/spirv", pack = build + "/assets/full_catalog.ffpack";
    ff_context_desc_t description{};
    description.backend = FF_GPU_VULKAN;
    description.compiled_shader_dir = shaders.c_str();
    description.initial_pack_path = pack.c_str();
    description.lut_cache_entries = 8;
    ff_context_t context = nullptr;
    check(ff_context_create(&description, &context), "create context");
    for (const Look& look : kLooks) {
        const bool isWanted = count == 3 || std::any_of(arguments + 3, arguments + count, [&](const char* id) {
            return std::strcmp(id, look.id) == 0;
        });
        if (isWanted) bake(context, look, arguments[2]);
    }
    return 0;
}
