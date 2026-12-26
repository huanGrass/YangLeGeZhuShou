#pragma once
#include "proposals.hpp"
#include "vista.hpp"

namespace tiles::mapped {
// Two small local regressors. Features are standardized in the first
// affine transform. Estimating the result never changes a rollout's moves.
template <int Inputs, int Outputs>
inline void accumulate(const float (&x)[Inputs], const float (&weight)[Inputs][Outputs],
                       float (&out)[Outputs], bool relu = false) {
    for (int i = 0; i < Inputs; i++) {
        const float v = x[i];
        if (v == 0 || (relu && v < 0)) continue;
        for (int j = 0; j < Outputs; j++) out[j] += v * weight[i][j];
    }
}
struct Outcome {
    static constexpr int first = 96, second = 48;
    float w[E][first], bias[first], u[first][second], next[second], head[second][4], intercept[4];

    // Win logit, expected left / 100, and ability to keep playing
    // without spending another item after six and eighteen turns.
    float evaluate(const float (&features)[E]) const {
        alignas(32) float h[first], s[second], y[4];
        std::copy(bias, bias + first, h);
        accumulate(features, w, h);
        std::copy(next, next + second, s);
        accumulate(h, u, s, true);
        std::copy(intercept, intercept + 4, y);
        accumulate(s, head, y, true);
        const auto prob = [](float x) { return 1 / (1 + std::exp(-x)); };
        return prob(y[0]) - .45f * y[1] + .03f * ((prob(y[2]) - 1) + (prob(y[3]) - 1));
    }
};
struct RankModel {
    static constexpr int first = 64, second = 32;
    float common[CG][first], action[CF][first], bias[first], u[first][second], next[second];
    float head[second], linear[CF];

    void prepare(const float (&context)[CG], float (&pre)[first]) const {
        std::copy(bias, bias + first, pre);
        accumulate(context, common, pre);
    }
    // The common position is evaluated once for all candidates. The
    // target is a difference, so no output intercept is needed.
    float score(const float (&pre)[first], const float (&features)[CF]) const {
        alignas(32) float h[first], s[second];
        std::copy(pre, pre + first, h);
        accumulate(features, action, h);
        std::copy(next, next + second, s);
        accumulate(h, u, s, true);
        float result = 0;
        for (int i = 0; i < second; i++) result += std::max(0.f, s[i]) * head[i];
        for (int i = 0; i < CF; i++) result += features[i] * linear[i];
        return result;
    }
};
} // namespace tiles::mapped
