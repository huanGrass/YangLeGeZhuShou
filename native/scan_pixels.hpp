#pragma once

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <vector>

namespace tiles {

// Read the complete RGBA projection, ignoring row padding. Only the scan
// uses the packed copy. The ImageReader plane stays intact for diagnostics.
inline const uint8_t* scanPixels(const uint8_t* source, int64_t capacity,
        int sourceWidth, int sourceHeight, int stride, int width, int height,
        std::vector<uint8_t>& packed) {
    if (!source || width < 1 || width > 900 || height < 1 || height > 4096 ||
        sourceWidth < width || sourceHeight < height || stride < 4LL * sourceWidth ||
        capacity < (sourceHeight - 1LL) * stride + 4LL * sourceWidth) return nullptr;

    const int row = width * 4;
    if (sourceWidth == width && sourceHeight == height) {
        if (stride == row) return source;
        packed.resize(row * height);
        for (int y = 0; y < height; ++y)
            std::memcpy(packed.data() + y * row, source + int64_t(y) * stride, row);
        return packed.data();
    }

    // Bilinear interpolation between pixel centres. Precompute the horizontal
    // offsets once per scan and use 8 fractional bits for each axis.
    struct Sample { int first, second, weight; };
    auto sample = [](int i, int src, int dst) -> Sample {
        const auto pos = (2LL * i + 1) * src - dst;
        const int index = int(pos / (2 * dst));
        const int weight = int((pos % (2 * dst) * 256 + dst) / (2 * dst));
        return {index, std::min(index + 1, src - 1), weight};
    };
    std::vector<Sample> columns(width);
    for (int x = 0; x < width; ++x) columns[x] = sample(x, sourceWidth, width);
    packed.resize(row * height);
    for (int y = 0; y < height; ++y) {
        const auto v = sample(y, sourceHeight, height);
        const auto top = source + int64_t(v.first) * stride;
        const auto bottom = source + int64_t(v.second) * stride;
        auto out = packed.data() + y * row;
        for (const auto& u : columns) {
            const int a = u.first * 4, b = u.second * 4;
            for (int c = 0; c < 4; ++c) {
                const int t = top[a+c] * (256-u.weight) + top[b+c] * u.weight;
                const int s = bottom[a+c] * (256-u.weight) + bottom[b+c] * u.weight;
                *out++ = uint8_t((t * (256-v.weight) + s * v.weight + 32768) >> 16);
            }
        }
    }
    return packed.data();
}

// Some protected projections preserve the layout and colours while smoothing
// away almost every fine edge. Compare contrast at two scales across the
// playfield, away from system bars, the floating controls and the tray.
inline bool blurredProjection(const uint8_t* pixels, int width, int height) {
    if (!pixels || width < 300 || width > 900 || height < 510 || height > 4096) return false;
    const int step = std::max(2, width / 120);
    const int nearRadius = std::max(1, width / 360);
    const int farRadius = 2 * step;
    int texturedBands = 0, broad = 0, sharp = 0;
    for (int band = 0; band < 3; ++band) {
        const int top = height * (16 + 18 * band) / 100;
        const int bottom = height * (34 + 18 * band) / 100;
        int samples = 0, changes = 0;
        for (int y = top; y < bottom; y += step) {
            for (int x = width / 8; x < width * 7 / 8; x += step) {
                const auto p = pixels + 4 * (y * width + x);
                auto contrast = [&](int radius) {
                    const int dx = 4 * radius, dy = dx * width;
                    int delta = 0;
                    for (int c = 0; c < 3; ++c) {
                        delta = std::max(delta, std::abs(p[c + dx] - p[c - dx]));
                        delta = std::max(delta, std::abs(p[c + dy] - p[c - dy]));
                    }
                    return delta;
                };
                ++samples;
                changes += contrast(farRadius) >= 60;
                sharp += contrast(nearRadius) >= 32;
            }
        }
        texturedBands += changes * 10 > samples;
        broad += changes;
    }
    // A flat background, a single soft patch or a sharp board with one
    // unreadable slot must not be diagnosed as a protected projection.
    return texturedBands >= 2 && sharp * 20 < broad;
}

} // namespace tiles
