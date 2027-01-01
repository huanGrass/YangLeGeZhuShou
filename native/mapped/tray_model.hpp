#pragma once
#include "tray_features.hpp"

namespace tiles::mapped::alternatives {
inline float relu(float a) {
    return std::max(0.f, a);
}
inline float sigmoid(float a) {
    return 1.f / (1.f + std::exp(-a));
}
template <int A, int B> struct Linear {
    float w[A][B], b[B];
    // Each layer writes into a separate buffer. Dense accumulation avoids
    // a branch per input in the small, frequently repeated symbol layers.
    void operator()(const float* x, float* __restrict y, bool positive = false,
                    const float* offset = nullptr) const {
        for (int k = 0; k < B; k++) y[k] = b[k] + (offset ? offset[k] : 0.f);
        if constexpr (B == 1) {
            for (int i = 0; i < A; i++) y[0] += w[i][0] * x[i];
        } else {
            for (int i = 0; i < A; i++)
                if (B <= 32 || x[i] != 0.f) {
                    for (int k = 0; k < B; k++) y[k] += w[i][k] * x[i];
                }
        }
        if (positive)
            for (int k = 0; k < B; k++) y[k] = relu(y[k]);
    }
};
struct Output {
    float prob[12];
    float logits[options + 3];
    float value() const { return .5f * (prob[0] + sigmoid(prob[1]) - .40f * prob[2]); }
    float goal() const {
        return .38f * (sigmoid(prob[3]) - .8f) + .26f * (sigmoid(prob[4]) - .5f) +
               .19f * (sigmoid(prob[5]) - .4f) + .17f * (sigmoid(prob[6]) - .3f);
    }
    int best() const {
        int k = -1;
        float high = -1e10f;
        for (int i = 0; i < options + 3; i++)
            if (logits[i] > high) {
                high = logits[i];
                k = i;
            }
        return k;
    }
};
// The board conditions both symbol and route encodings. Max and sum
// pooling remove any dependence on the order of the input symbols.
struct Network {
    Linear<128, 64> board;
    Linear<40, 32> token;
    Linear<32, 16> kind;
    Linear<64, 32> route;
    Linear<160, 64> pool;
    Linear<64, 32> value;
    Linear<32, 12> tail;
    Linear<64, 32> ask;
    Linear<32, 24> score;
    Linear<24, 1> rank;
    Linear<64, 3> items;
    static constexpr int length = 28048;
    void forward(const Features& x, Output& out, bool actor = true, bool critic = true) const {
        float v[64], symbols[kinds][16], local[32], routes[options][32], stats[160]{}, z[64];
        board(x.state, v);
        for (int j = 0; j < 64; j++) stats[j] = relu(v[j]);
        for (int k = 0; k < kinds; k++) {
            token(x.symbol[k], local, true, v);
            kind(local, symbols[k], true);
            for (int j = 0; j < 16; j++) {
                stats[64 + j] = std::max(symbols[k][j], stats[64 + j]);
                stats[80 + j] += symbols[k][j] * .25f;
            }
        }
        int r = 0;
        for (; r < options && x.action[r][0] != 0.f; r++) {
            int k = int(x.action[r][0]) - 1;
            float a[64];
            a[0] = 0;
            std::copy(x.action[r] + 1, x.action[r] + 48, a + 1);
            std::copy(symbols[k], symbols[k] + 16, a + 48);
            route(a, routes[r], true, v + 32);
            for (int j = 0; j < 32; j++) {
                stats[96 + j] = std::max(routes[r][j], stats[96 + j]);
                stats[128 + j] += routes[r][j] * .25f;
            }
        }
        pool(stats, z, true);
        if (critic) {
            value(z, local, true);
            tail(local, out.prob);
        }
        if (!actor) return;
        ask(z, local);
        std::fill(out.logits, out.logits + options + 3, -1e15f);
        for (int i = 0; i < r; i++) {
            float a[32], b[24];
            for (int j = 0; j < 32; j++) a[j] = relu(routes[i][j] + local[j]);
            score(a, b, true);
            rank(b, out.logits + i);
        }
        items(z, out.logits + options);
    }
};
static_assert(sizeof(Network) == 4 * Network::length);

using model::unpack;
#include "tray.inc"
namespace quota {
#include "tray_quota.inc"
}

template <void (*init)(Network&)> inline const Network& trained() {
    static const Network instance = []() {
        Network data;
        init(data);
        return data;
    }();
    return instance;
}

inline const Network& network(bool counted = false) {
    return counted ? trained<quota::initialize>() : trained<initialize>();
}

struct Scorer {
    bool byQuota = false;
    Routes c;
    Output o;
    // Use the ordinary model to rank visible picks. A rotating card is
    // represented by its face *now*. Only World handles the subsequent
    // redraws. After payout, a spent bolt behaves like an ordinary face.
    // It can share the final input channel only if that channel is free.
    static bool ordinaryView(const Public& actual, Public& view) {
        if (actual.early()) return false;
        view = actual;
        view.mode = Ordinary;
        if (!actual.paid()) return true;
        if (actual.used[kinds] || actual.tray.count[kinds] || actual.undoFace == kinds) return false;
        for (auto& face : view.face) {
            if (face == kinds) return false;
            if (face == 17) face = kinds;
        }
        auto& tray = view.tray;
        for (int i = 0; i < tray.n; ++i)
            if (tray.face[i] == 17) tray.face[i] = kinds;
        std::swap(tray.count[kinds], tray.count[17]);
        std::swap(view.used[kinds], view.used[17]);
        if (view.undoFace == 17) view.undoFace = kinds;
        return true;
    }

    bool evaluate(const Public& actual, const Piles& piles, bool critic = true, bool actor = true) {
        Public view;
        if (actual.mode != Ordinary && !ordinaryView(actual, view)) return false;
        const auto& p = actual.mode == Ordinary ? actual : view;
        Features x{};
        if (!c.encode(p, piles, x, byQuota && actual.mode == Ordinary)) return false;
        network(c.counted).forward(x, o, actor, critic);
        if (!actor) return true;
        auto& y = o.logits;
        if (!p.items.revive && p.tray.n == 6)
            for (int j = 0; j < c.r; j++)
                if (p.tray.count[c.cards[j].f] != 2) y[j] = -1e15f;
        if (!p.items.move || p.tray.n < 3) y[options] = -1e15f;
        if (!p.items.undo || p.undo < 0 || !p.tray.count[p.undoFace]) y[options + 1] = -1e15f;
        if (!p.items.shuffle || !p.live.any()) y[options + 2] = -1e15f;
        return true;
    }
};
} // namespace tiles::mapped::alternatives
