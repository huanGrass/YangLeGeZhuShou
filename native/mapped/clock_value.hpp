#pragma once
#include "weights.hpp"

namespace tiles::mapped::timed {
// Both the JavaScript and the native planner check the matched supply.
// A layout without complete metadata continues to use the ordinary review.
inline bool applies(const Public& p) {
    const auto& supply = p.g->supply;
    if (!p.early() || p.goal != 12 || supply.gold != 18 || supply.fixed.count() != 12 ||
        supply.kinds != 14 || p.g->n != 282 || p.active < 75 || p.active > 198)
        return false;
    // Match the public geometry, even if another map uses the same supply.
    int blind = 0, open = 0, covers = 0;
    for (int i = 0; i < p.g->n; ++i) {
        const auto& s = p.g->slot[i];
        blind += s.blind;
        open += !s.blockers.any();
        covers = std::max(covers, s.blockers.count());
    }
    return blind == 21 && open == 36 && covers == 42;
}

constexpr int extra = 96, inputs = E + extra;

// Tile types are anonymous, so use counts and locations rather than type
// numbers. The first two regions are the blind stacks, the next two are
// the main piles and the last region contains the shallower matches.
inline void describe(const Public& p, float* out) {
    FeatureWriter<extra> x{out};
    const auto& g = *p.g;
    const auto& h = p.tray;
    int live[5]{}, open[5]{}, shown[5]{}, mate[5]{}, near[5]{}, next[5]{}, height[5]{};
    int right = 0;
    for (int i = 0; i < g.n; i++) right = std::max(right, g.slot[i].x);
    const auto group = [&](const Slot& t) {
        const int side = 2 * t.x < right ? 0 : 1;
        return t.blind ? side : PileOpening::central(t) ? 2 + side : 4;
    };
    int hidden = 0, n = 0, soon = 0, blind = 0, fixed = 0, active = 0;
    int unrevealed = 0, reachable = 0, covered = 0, timers[5]{};
    int total[K]{}, field[K]{}, far[K]{};
    for (int c = 0; c < 3; c++) {
        for (int j = 0; j < p.reserve[c]; j++) {
            const int f = p.face[S + 2 * c + j];
            ++total[f];
            ++n;
            if (j + 1 == p.reserve[c]) ++field[f];
        }
    }
    p.live.each([&](int i) {
        const auto& t = g.slot[i];
        const int k = group(t);
        ++live[k];
        height[k] = std::max(height[k], t.height);
        const bool ready = p.ready.test(i);
        const int pending = (t.blockers & p.live).count();
        if (g.supply.fixed.test(i) && p.early() && !ready) {
            ++fixed;
            unrevealed += !p.known.test(i);
            reachable += pending <= 3;
        }
        if (!p.known.test(i)) {
            ++hidden;
            soon += pending <= 2;
            return;
        }
        const int f = p.face[i];
        ++total[f];
        ++shown[k];
        ++n;
        if (!ready) {
            covered += f == 17;
            next[k] += pending <= 1;
            near[k] += pending <= 2;
            if (pending >= 4) ++far[f];
            return;
        }
        ++field[f];
        ++open[k];
        blind += t.blind;
        if (p.tick[i]) {
            ++timers[p.tick[i]];
            ++active;
        }
        mate[k] += h.count[f] > 0;
    });
    const int left = g.supply.gold - p.used[17], need = std::max(p.needed(), 0);
    const int free = std::max(0, p.active - n - h.n);
    const int unknown = left - h.count[17] - total[17];
    const int future = p.early() ? active + unrevealed + covered : 0;
    const int slack = p.early() ? g.supply.gold - p.goal - p.expired : 0;
    for (int i = 0; i < 5; i++) {
        x(live[i] * .05f);
        x(open[i] * .25f);
        x(shown[i] * .1f);
        x(mate[i] * .3f);
        x(near[i] * .2f);
        x(next[i] * .25f);
        x(height[i] * .05f);
    }
    for (int c = 0; c < 4; c += 2) {
        x(std::min(live[c], live[c + 1]) * .1f);
        x(std::abs(live[c] - live[c + 1]) * .1f);
        x(std::min(open[c], open[c + 1]));
        x(std::abs(open[c] - open[c + 1]));
    }
    x(blind);
    x(hidden - free);
    x(soon);
    x((live[0] + live[1] + live[4]) / float(std::max(1, p.active)));
    x(left * .3333f);
    x(left <= 0);
    x(left == 3);
    x(left == 6);
    x(total[17]);
    x(unknown);
    x(p.early());
    x(p.early() ? p.expired : 0);
    x(p.early() && p.expired >= 4);
    x(fixed);
    x(active);
    x(unrevealed);
    x(reachable);
    x(need);
    x(p.early() ? future - need : 0);
    x(std::max(0, need - future));
    x(slack);
    x(slack < 0);
    x(need == 1);
    x(need == 2);
    x(need == 3);
    x(need >= 4);
    x(p.early() && p.used[17] + h.count[17] + need >= 16);
    x(p.early() && (h.count[17] + need) % 3 == 0);
    for (int i = 1; i <= 4; i++) x(timers[i]);

    int stuck = 0, compact = 0, single = 0, lonely = 0, duos = 0, triples = 0;
    float topWeight = 0, nearWeight = 0, pairWeight = 0, missWeight = 0;
    for (int f = 1; f < K; f++) {
        const int observed = total[f] + h.count[f], access = field[f] + h.count[f];
        // Smallest unseen supply compatible with the visible copies and
        // the 18-or-21 regular quota. Only the sampler draws actual faces.
        const int deficit = (3 - observed % 3) % 3;
        const int supply = std::max(deficit, (f == 17 ? g.supply.gold : 18) - observed - p.used[f]);
        stuck += h.count[f] && observed - far[f] < 3;
        compact += access == 3;
        single += field[f] && access == 1;
        lonely += observed == 1;
        duos += observed == 2;
        triples += observed == 3;
        if (access == 2) topWeight += supply;
        if (observed == 2) nearWeight += supply;
        if (h.count[f] == 2) pairWeight += supply;
        if (access == 1 && h.count[f]) missWeight += supply;
    }
    x(stuck);
    x(compact);
    x(single);
    x(lonely);
    x(duos);
    x(triples);
    const float den = 1.f / std::max(1, free);
    x(topWeight * den);
    x(nearWeight * den);
    x(pairWeight * den);
    x(missWeight * den);
    x((unknown - unrevealed) * den);
    x(p.items.revive + p.items.move);
    x(p.items.shuffle);
    x(p.items.undo);
    x(p.tray.n >= 5);
    x(p.tray.n == 6);
    x(p.tray.n >= 5 && p.items.revive);
    x(p.tray.n >= 5 && p.items.move);
    x((p.active - 108) / 45.f);
    x((p.active - 108) / 45.f * (p.active - 108) / 45.f);
    x.finish();
}

struct Outlook {
    static constexpr int first = 96, second = 48;
    float w[inputs][first], bias[first], u[first][second], next[second];
    float head[second][4], intercept[4];

    // Estimate the chance of clearing, the number left in hundreds,
    // the chance of collecting and twelve-step item retention.
    void predict(const float (&x)[inputs], float (&v)[4]) const {
        alignas(32) float a[first], b[second];
        std::copy(bias, bias + first, a);
        accumulate(x, w, a);
        std::copy(next, next + second, b);
        accumulate(a, u, b, true);
        std::copy(intercept, intercept + 4, v);
        accumulate(b, head, v, true);
        for (int i : {0, 2, 3}) v[i] = 1.f / (1.f + std::exp(-v[i]));
    }
};

using model::unpack;
#include "clock_weights.inc"
inline const Outlook& forecast() {
    static const auto network = [] {
        Outlook m{};
        initProspect(m);
        return m;
    }();
    return network;
}
} // namespace tiles::mapped::timed
