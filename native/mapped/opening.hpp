#pragma once
#include "board.hpp"

namespace tiles::mapped {

// Saving the cover of one group keeps matching cards available while we
// work down another. The ranking never adds an unknown face to a clear.
struct PileOpening {
    static constexpr int width = 28, horizon = 14, stop = 165;
    static constexpr float discount = 0.990796924f;
    static bool applies(const Public& p, bool paired, bool branches = false) {
        return (branches || (paired && p.active <= 285)) && p.mode == Ordinary && p.active > stop &&
               p.tray.n < 7 && (p.items.revive || (branches && p.items.move && p.tray.n < 6));
    }

    // The template marks the core rows to keep and those to open first.
    // A blocker shared between the two groups gets credit in
    // proportion to the number of distinct positions it can uncover.
    struct Branches {
        Mask main{}, sides{};
        bool read(const Layout& g, const int32_t* slots, bool pairedCover = false) {
            main = sides = {};
            for (int i = 0; i < g.n; ++i) {
                const bool large = slots[i] & (1 << 16), small = slots[i] & (1 << 17);
                if (!large && !small) continue;
                if ((large && small) || g.slot[i].blind) return false;
                (large ? main : sides).set(i);
            }
            const int kept = main.count(), first = sides.count();
            if (pairedCover) return kept == first && first >= 40 && first % 2 == 0;
            return first >= 20 && kept > first;
        }
        float difference(const Slot& s, int i) const {
            Mask reachable = s.below;
            reachable.set(i);
            const int a = (reachable & main).count(), b = (reachable & sides).count();
            return a + b ? float(a - b) / (a + b) : 0.f;
        }
    };
    const Branches* branches = nullptr;

    // Span is the greatest number of ancestors of this tile or any
    // descendant. Include the cover of each deep stack, not the blind piles.
    static bool central(const Slot& s) { return !s.blind && s.span > 30; }

    bool vertical = true;
    int middle = 0, load[2]{};
    int axis(const Slot& s) const { return vertical ? s.y : s.x; }
    static bool verticalAxis(const Layout& layout) {
        // Use the full template to keep the axis fixed, even when one side
        // has already shrunk. Split the remaining cover at its midpoint.
        int xmin = 4096, xmax = -4096, ymin = 4096, ymax = -4096;
        for (int i = 0; i < layout.n; ++i) {
            const auto& s = layout.slot[i];
            if (!central(s)) continue;
            xmin = std::min(xmin, s.x);
            xmax = std::max(xmax, s.x);
            ymin = std::min(ymin, s.y);
            ymax = std::max(ymax, s.y);
        }
        return ymax - ymin >= xmax - xmin;
    }
    void inspect(const Public& p, const Branches* groups = nullptr) {
        branches = groups;
        if (branches) return;
        vertical = verticalAxis(*p.g);
        int low = 4097, high = -4097;
        p.live.each([&](int i) {
            const auto& s = p.g->slot[i];
            if (central(s)) {
                low = std::min(low, axis(s));
                high = std::max(high, axis(s));
            }
        });
        middle = low + high;
        load[0] = load[1] = 0;
        p.live.each([&](int i) {
            const auto& s = p.g->slot[i];
            if (central(s)) ++load[2 * axis(s) > middle];
        });
    }

    float difference(const Slot& s) const {
        int side = 2 * axis(s) > middle;
        return std::clamp((load[side] - load[1 - side]) * .125f, -1.f, 1.f);
    }

    struct Exposures {
        int selectable = 0, corner = 0;
    };
    // Count newly uncovered positions without inspecting their contents.
    static Exposures exposes(const Public& p, int i) {
        Exposures result;
        (p.g->slot[i].under & p.live).each([&](int j) {
            if (p.known.test(j)) return;
            const auto& s = p.g->slot[j];
            if (s.covering(p.live) == 1) {
                ++result.selectable;
            } else if (!s.blind) {
                for (const auto& q : s.covers) {
                    if (q.test(i) && (q & p.live).count() == 1) {
                        ++result.corner;
                        break;
                    }
                }
            }
        });
        return result;
    }

    // Weights fitted jointly on simulated openings. Keep the projected
    // value of taking a card separate from the first-pick preference.
    struct Score {
        float gain, bonus;
    };
    static float reserveGain(bool leaf) { return -2.6698525f - 3.12141323f + (leaf ? 0.377409965f : 0.f); }
    Score rate(const Public& p, int i, float pressure, bool ready, int open, int held, int accessible,
               int visible) const {
        const auto& s = p.g->slot[i];
        bool leaf = !s.work;
        auto exposed = ready ? exposes(p, i) : Exposures{};
        float gain = 2.32579613f * std::sqrt(std::max(0.f, pressure - 1)) + 1.80781746f * s.height +
                     3.36754584f * std::sqrt(float(s.work));
        if (s.blind) gain *= 2.23863959f;
        if (central(s)) {
            gain += 6.01708841f;
            const bool fork = s.children.count() >= 2;
            if (fork) gain += 0.157030925f;
            // Prefer exposing the shorter side. Keep the other pile's
            // already visible matches available for longer.
            gain -= 14.2214775f * (branches ? branches->difference(s, i) : difference(s));
            if (s.height > 0 && s.height < 12) gain += 1.35575521f;
            if (fork && !open) gain -= 0.52210778f;
        } else if (!s.blind) {
            gain -= 1.46690202f;
        }
        const bool noReveal = ready && s.work && !exposed.corner && !exposed.selectable;
        gain -= 0.877351403f * (accessible && held + accessible == 2) +
                1.63119197f * (visible + held == 2) + 1.60786533f * (s.work >= 2 && s.span <= 30) -
                2.22213888f * (s.blind && s.work > 7) + 2.42359304f * noReveal;
        float value = gain - 1.27963686f * open - 1.08990455f * exposed.selectable -
                      0.413662463f * exposed.corner - 2.6698525f + (leaf ? 0.377409965f : 0.f);
        float bonus = 0.726575971f * gain + 0.528324664f * exposed.selectable -
                      1.94466293f * exposed.corner - 2.34656644f * open + 1.16931069f * (held == 1) +
                      4.4880805f * (held == 2) + 2.11307788f * (accessible + held >= 3) +
                      0.0797442496f * (held && visible + held < 3) + 3.02179265f * leaf;
        return {value, bonus};
    }
};
} // namespace tiles::mapped
