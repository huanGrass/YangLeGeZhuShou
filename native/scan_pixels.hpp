#pragma once

#include <algorithm>
#include <cstdint>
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

} // namespace tiles
