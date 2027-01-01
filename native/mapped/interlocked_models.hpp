#pragma once
#include "weights.hpp"

namespace tiles::mapped::interlocked {

// Dimensions of the shared position, the individual candidate, and the
// final policy inputs after adding the short visible-only beam statistics.
constexpr int contextSize = 80, actionSize = 80, policyContext = 112, policyAction = 144, policyOptions = 8,
              outcomeSize = 224, revealContext = 48, revealChoice = 40;
struct PolicyInputs {
    float context[policyContext], x[policyOptions][policyAction];
};
// A split first layer evaluates the common context only once. Later
// calls continue accumulating into a copy for each choice. ReLU, if
// enabled, is applied to the input of the next affine transformation.
template <int I, int O> struct Layer {
    float w[I][O], b[O];
    // Input and output are separate buffers, including the split layers.
    void apply(const float* x, float* __restrict y, bool relu = true, int begin = 0, int last = I) const {
        if (!begin) std::copy(b, b + O, y);
        for (int i = begin; i < last; i++) {
            float v = x[i - begin];
            if constexpr (O <= 32) {
                if (relu) v = std::max(0.f, v);
            } else if (relu ? v <= 0 : v == 0) {
                continue;
            }
            for (int j = 0; j < O; j++) y[j] += v * w[i][j];
        }
    }
};
struct PolicyModel {
    Layer<policyContext + policyAction, 64> l;
    Layer<64, 32> m;
    Layer<32, 1> u;
    void predict(const PolicyInputs& s, int n, float* out) const {
        float z[64];
        l.apply(s.context, z, false, 0, policyContext);
        for (int i = 0; i < n; i++) {
            float h[64], g[32];
            std::copy(z, z + 64, h);
            l.apply(s.x[i], h, false, policyContext);
            m.apply(h, g);
            u.apply(g, out + i);
        }
    }
};
inline float logistic(float x) { return 1.f / (1.f + std::exp(-x)); }
struct RevealModel {
    Layer<revealContext + revealChoice, 32> a;
    Layer<32, 16> b;
    Layer<16, 1> c;
    float measure(const float* shared, const float* x) const {
        float h[32], v[16], s;
        std::copy(shared, shared + 32, h);
        a.apply(x, h, false, revealContext);
        b.apply(h, v);
        c.apply(v, &s);
        return s * .05f;
    }
};

struct Weights;
inline void initialize(Weights&);
struct Weights {
    Weights() { initialize(*this); }
    PolicyModel actor;
    RevealModel reveal;
};
using model::unpack;
#include "interlocked.inc"
inline const Weights& weights() {
    static const Weights data;
    return data;
}
} // namespace tiles::mapped::interlocked
