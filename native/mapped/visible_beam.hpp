#pragma once
#include "beam.hpp"
#include <array>
#include <limits>

namespace tiles::mapped {
// The initial visible-only search in supply_beam.mjs is separate from
// Beam's native review. It uses doubles, stable ordering and an exact
// comparison of consumed sets. Preserve all three, including tied scores.
struct VisibleBeam {
    static constexpr int limit = 96, widthLimit = 36, header = 14, stride = 6;
    static constexpr int preview = 6;
    static constexpr int unsupported = -2;
    struct Card {
        Bits need, unlock;
        double gain;
        int face;
        bool leaf, undo, stored, ticking;
        u32 timer;
    };
    struct Route {
        Bits got;
        u32 one, two, singles, pairs;
        // Timers are indexed independently of the 96 card positions.
        // A draw with the same picked set can have different deadlines.
        std::array<u32, 4> timers;
        int collected;
        int load, first, size;
        bool parked;
        double reward, score;
        u8 stock[K], list[limit], prefix[preview];

        int debt(int cap) const {
            int d = load - 2 * cnt(two & singles);
            return d < cap - 1 ? d - cnt(one & pairs) : d;
        }
    };
    Card cards[limit];
    Route pool[2 * widthLimit];

    static bool integer(double x, double max) {
        return x >= 0 && x <= max && x == std::floor(x);
    }
    // One bounded, byte-addressed buffer. On success replace its prefix
    // with the best score, acceptance threshold and per-first-pick scores.
    int run(void* data, size_t bytes) {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
        double in[header + stride * limit + 5];
        if (!data || bytes > sizeof(in) || bytes % sizeof(double)) return unsupported;
        const int words = int(bytes / sizeof(double));
        // Legacy timed requests have four extra words. The fifth carries
        // an explicit target and makes older hosts fall back to JS.
        if (words <= header) return unsupported;
        const int extra = (words - header) % stride;
        if (extra && extra != 4 && extra != 5) return unsupported;
        const bool timed = extra != 0;
        const int end = words - extra;
        if (end <= header || (end - header) % stride) return unsupported;
        const int n = (end - header) / stride;
        std::memcpy(in, data, bytes);
        for (int i = 0; i < words; ++i)
            if (!std::isfinite(in[i])) return unsupported;
        if (!integer(in[0], widthLimit) || !in[0] || !integer(in[1], 14) || !in[1] ||
            !integer(in[2], 10) || in[2] < 7 || !integer(in[4], (1 << K) - 1) ||
            !integer(in[5], (1 << K) - 1) || !integer(in[6], 7)) return unsupported;
        const int width = int(in[0]), steps = int(in[1]), cap = int(in[2]);
        const double transfer = in[3], cover = in[7], penalty = in[8], cost = in[9],
                     isolation = in[10], variety = in[11], supply = in[12], decay = in[13];
        auto& root = pool[0];
        root = {};
        root.one = u32(in[4]);
        root.two = u32(in[5]);
        root.load = int(in[6]);
        if (extra == 5 && (!integer(in[end + 4], S) || !in[end + 4])) return unsupported;
        const int goal = extra == 5 ? int(in[end + 4]) : 10;
        if (timed && (!integer(in[end], goal - 1) || !integer(in[end + 1], 1))) return unsupported;
        root.collected = timed ? int(in[end]) : 0;
        const bool finalTimer = timed && root.collected + 1 == goal;
        const bool revive = timed && in[end + 1] != 0;
        const double takeGold = timed ? in[end + 2] : 0;
        const double missGold = timed ? in[end + 3] : 0;
        int timerCount = 0;
        std::fill_n(cards, n, Card{});
        for (int i = 0; i < n; ++i) {
            const double* row = in + header + stride * i;
            if (!row[0]) continue; // no public path
            if (!integer(row[0], K - 1) || !integer(row[1], timed ? 79 : 15) ||
                !integer(row[3], UINT32_MAX) || !integer(row[4], UINT32_MAX) ||
                !integer(row[5], UINT32_MAX)) return unsupported;
            auto& t = cards[i];
            t.face = int(row[0]);
            const int flags = int(row[1]);
            t.leaf = flags & 2;
            t.undo = flags & 4;
            t.stored = flags & 8;
            const int ticks = flags >> 4;
            if (ticks) {
                if (timerCount >= 32 || t.face != 17) return unsupported;
                t.timer = 1u << timerCount++;
                t.ticking = flags & 1;
                if (t.ticking) root.timers[ticks - 1] |= t.timer;
            }
            t.gain = row[2];
            t.need = {u64(row[3]) | (u64(row[4]) << 32), u64(row[5])};
            if (flags & 1) {
                if (t.need.x || t.need.y) return unsupported;
                root.list[root.size++] = u8(i);
                root.singles |= 1u << t.face;
                if (++root.stock[t.face] >= 2) root.pairs |= 1u << t.face;
            }
            // Each child opens exactly once, when the last blocker is taken.
            t.need.each([&](int p) { if (p < n) cards[p].unlock.add(i); });
        }
        const int initial = cnt(root.singles), openings = cnt(root.pairs);
        Route* order[2 * widthLimit];
        for (int i = 0; i < 2 * width; ++i) order[i] = pool + i;
        auto beam = order, out = order + width;
        // The existing input buffer has room after the score vector even
        // for n=1. NaN distinguishes the extension from an older host's
        // untouched finite input. Indices are one based, zero ends the path.
        double result[2 + limit + 1 + preview];
        result[2+n] = std::numeric_limits<double>::quiet_NaN();
        std::fill_n(result + 3 + n, preview, 0.);
        std::fill_n(result, 2 + n, -std::numeric_limits<double>::infinity());
        int chosen = -1, size = 1;
        double discount = 1;
        for (int step = 0; step < steps; ++step, discount *= decay) {
            int count = 0;
            for (int j = 0; j < size; ++j) {
                const auto& s = *beam[j];
                u32 leaves = 0, stored = 0;
                for (int k = 0; k < s.size; ++k) {
                    const int i = s.list[k];
                    const auto& t = cards[i];
                    if (!step && t.undo) continue;
                    const u32 bit = 1u << t.face;
                    if (t.leaf) {
                        // A reserve copy can carry a different score from the same board face.
                        u32& seen = t.stored ? stored : leaves;
                        if (seen & bit) continue;
                        seen |= bit;
                        if (!(bit & s.two) && (!(bit & s.one & s.pairs) || s.load >= cap - 1)) continue;
                    }
                    const int load = s.load + ((s.two & bit) ? -2 : 1);
                    const bool collect = timed && (t.timer & (s.timers[0] | s.timers[1] |
                                                              s.timers[2] | s.timers[3]));
                    const bool payout = collect && s.collected + 1 == goal;
                    if (load >= cap && !(payout && (revive || (finalTimer && t.ticking)))) continue;
                    Route v;
                    v.load = load;
                    v.got = s.got;
                    v.got.add(i);
                    v.one = (s.one & ~bit) | (bit & ~(s.one | s.two));
                    v.two = (s.two & ~bit) | (s.one & bit);
                    v.singles = s.singles;
                    v.pairs = s.pairs;
                    std::memcpy(v.stock, s.stock, K);
                    if (--v.stock[t.face] < 2) v.pairs &= ~bit;
                    if (!v.stock[t.face]) v.singles &= ~bit;
                    if (timed) {
                        v.timers = {s.timers[1] & ~t.timer, s.timers[2] & ~t.timer,
                                    s.timers[3] & ~t.timer, 0};
                        v.collected = s.collected + int(collect);
                    }
                    v.size = s.size - 1;
                    t.unlock.each([&](int x) {
                        if (v.got.lacks(cards[x].need)) return;
                        if (timed) v.timers[3] |= cards[x].timer;
                        const int f = cards[x].face;
                        v.list[v.size++] = u8(x);
                        v.singles |= 1u << f;
                        if (++v.stock[f] >= 2) v.pairs |= 1u << f;
                    });
                    const int opened = v.size - (s.size - 1), debt = v.debt(cap);
                    const bool park = transfer && !s.parked && load >= 7 && !payout;
                    v.parked = s.parked || park;
                    double gain = t.gain + cover * opened;
                    // Timers can occupy 32 bits. cnt() is for the 18-bit face mask only.
                    if (timed) gain += int(collect) * takeGold - pop(s.timers[0] & ~t.timer) * missGold;
                    v.reward = s.reward + (gain - (park ? transfer : 0)) * discount;
                    double value = v.reward - penalty * debt * debt - cost * load;
                    if (isolation) value -= isolation * cnt(v.one & ~v.singles);
                    if (variety) value += variety * (cnt(v.singles) - initial);
                    if (supply) value += supply * (cnt(v.pairs) - openings);
                    // The random reward ends the route before another pick.
                    if (payout) value = v.reward + discount * (22 + 3 * cnt(v.one | v.two));
                    v.first = step ? s.first : i;
                    std::memcpy(v.prefix, s.prefix, preview);
                    if (step < preview) v.prefix[step] = u8(i + 1);
                    auto& best = result[2 + v.first];
                    if (value > best) best = value;
                    if (value > result[0]) {
                        result[0] = value;
                        chosen = v.first;
                        for (int p = 0; p < preview; ++p) result[3+n+p] = v.prefix[p];
                    }
                    if (payout || step + 1 == steps || (count == width && out[count - 1]->score >= value)) continue;
                    int pos = 0;
                    while (pos < count && (!(out[pos]->got == v.got) || out[pos]->parked != v.parked ||
                        (timed && (out[pos]->collected != v.collected || out[pos]->timers != v.timers)))) ++pos;
                    if (pos < count && out[pos]->score >= value) continue;
                    if (pos == width) --pos;
                    else if (pos == count) ++count;
                    auto* x = out[pos];
                    while (pos && out[pos - 1]->score < value) {
                        out[pos] = out[pos - 1];
                        --pos;
                    }
                    out[pos] = x;
                    v.score = value;
                    std::memcpy(v.list, s.list, s.size - 1);
                    if (k < s.size - 1) v.list[k] = s.list[s.size - 1];
                    std::memcpy(x, &v, sizeof(v));
                }
            }
            if (!count) break;
            size = count;
            std::swap(beam, out);
        }
        // JS alternates two arrays and retains a reference to the original
        // object, including its later reuse. Read that same slot here.
        const int debt = root.debt(cap);
        result[1] = -penalty * debt * debt - cost * root.load;
        std::memcpy(data, result, (3 + n + preview) * sizeof(double));
        return chosen;
    }
};
} // namespace tiles::mapped
