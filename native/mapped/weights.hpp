#pragma once
#include "models.hpp"

namespace tiles::mapped {
namespace model {
template <size_t N> void unpack(float (&x)[N], const int16_t (&packed)[N], float scale) {
    for (size_t i = 0; i < N; i++) x[i] = packed[i] * scale;
}
template <size_t M, size_t N> void unpack(float (&x)[M][N], const int16_t (&packed)[M * N], float scale) {
    for (size_t i = 0; i < M; i++)
        for (size_t j = 0; j < N; j++) x[i][j] = packed[i * N + j] * scale;
}
#include "weights.inc"
struct Weights {
    RankModel rank;
    Outcome outcome;
    Weights() { initialize(rank, outcome); }
};
// Immutable, shared by all analysis contexts. No files or network access.
inline const Weights& weights() {
    static const Weights data;
    return data;
}
} // namespace model
} // namespace tiles::mapped
