#pragma once
#include "tray_model.hpp"

namespace tiles::mapped::alternatives {
// On a complete layout, compare moves on the same hypothetical deals,
// including tiles moved to reserve. The lightning planner handles live timers.
// If the proposed pick leads to a known clear, require the alternative
// to preserve a clear too. Compare items only without a known clear.
struct Review {
    static constexpr int choices = 6, samples = 24, horizon = 16;
    static constexpr int routeSamples = 20, routeSteps = 12, specialSamples = 12;
    static constexpr int routeChoices = 3;
    static constexpr float policyScale = .0024f, threshold = .014f, uncertainty = .4f;
    static constexpr int routeStart = 246, specialStart = 204;
    static constexpr float routeThreshold = .0046f, routeUncertainty = .78f;
    static constexpr float specialThreshold = .005f, specialUncertainty = .57f;
    Piles piles;
    Mask shallow{};
    bool conserve = false;
    Scorer scorer;
    Competent player;
    interlocked::RevealEffect effect;
    interlocked::Symbols symbols;
    Vista vista;
    Inventory stock;
    struct Cell {
        u64 key;
        float value;
        int action;
    };
    static constexpr int capacity = 8192;
    Cell memo[capacity]{};
    u64 epoch = 1;
    struct Candidate {
        int action;
        float priority, prior, total, squares;
        bool dropped = false;

        float error(const Candidate& reference, int tries) const {
            const float d = (total - reference.total) / tries;
            return sqrtf(std::max(0.f, (squares - tries * d * d) / (tries * (tries - 1))));
        }
    };

    struct Comparison {
        Candidate moves[choices];
        bool clear;
    };

    explicit Review(const Layout& layout) {
        piles.analyze(layout);
        for (int i = 0; i < layout.n; ++i) {
            const auto& slot = layout.slot[i];
            if (!slot.blind && slot.span <= 26) shallow.set(i);
        }
        symbols.verticalAxis = PileOpening::verticalAxis(layout);
    }

    // Leave some of the shorter stacks available while working through
    // deep piles. Fade the bonus out as the endgame approaches.
    float shallowValue(const Public& p) const {
        if (!conserve || p.active <= 90) return 0;
        const float weight = std::min(1.f, (p.active - 90.f) / 96);
        const float rest = (p.live & shallow).count() - .18f * p.active;
        return std::clamp(.0143f * rest * weight, -.08f, .085f);
    }

    static bool pressure(const Public& p) {
        return p.active >= 21 && p.active <= PileOpening::stop && interlocked::Search::maySpend(p);
    }

    static bool compareRoutes(const Public& p) {
        int start = p.mode == Ordinary ? routeStart : specialStart;
        return p.active >= 36 && p.active <= start && p.tray.n >= 4 && p.tray.n <= 6;
    }

    static bool applies(const Public& p) { return !p.early() && (pressure(p) || compareRoutes(p)); }

    static u64 stateKey(const Public& p) {
        u64 h = interlocked::Search::positionKey(p);
        // A frozen card may be back on the board after an undo.
        if (p.mode == Color) {
            for (u64 word : p.color.x) h = (h ^ word) * 0x9e3779b97f4a7c15ull;
            // Two redraw paths can converge on the same visible board
            // with different counts of previously frozen symbols.
            for (int f : {1, 9}) {
                u64 counts;
                std::memcpy(&counts, p.colors + f, sizeof(counts));
                h = (h ^ counts) * 0x2545f4914f6cdd1dull;
            }
            h = (h ^ p.shown) * 0x27bb2ee687b0b0fdull;
        }
        if (p.paid()) h ^= u64(p.used[17]) * 0x9e3779b97f4a7c15ull;
        return h;
    }

    // The exposure correction assumes exchangeable faces. A rotating
    // triple has a separate population and can redraw during this path.
    static void plainPool(const World& w, int* pool) {
        interlocked::Search::countPool(w, pool);
        const auto& p = w.p;
        if (p.mode == Color)
            p.color.each([&](int j) {
                if (!p.known.test(j)) --pool[w.hidden[j]];
            });
    }

    float exposure(const Public& p, Mask before, int j, const int* pool) {
        if (p.mode != Color) return effect.luck(p, before, j, pool);
        Public plain = p;
        plain.active -= p.color.count() - (p.color & before).count();
        return effect.luck(plain, before, j, pool);
    }

    float estimate(const Public& p) {
        interlocked::Input in{};
        if (symbols.encode(p, in)) {
            float z[12];
            interlocked::sym().eval(in, z);
            return .32f * sigmoid(z[0]) + .68f * sigmoid(z[1]) - .074f * z[2];
        }
        float x[E];
        vista.encode(p, x);
        return model::weights().outcome.evaluate(x);
    }

    // Alternate between the learned policy and two visible-only beams.
    // A state may be shared by different paths within this comparison.
    float assess(const Public& p, int& a, int style, bool score) {
        const u64 key = stateKey(p) + (style + 1 + score * 5) * 0x168f84ca5acf082dull + epoch;
        auto& e = memo[key & (capacity - 1)];
        if (e.key == key && key) {
            a = e.action;
            return e.value;
        }
        const bool ok = (score || style == 0) && scorer.evaluate(p, piles, score, style == 0);
        float value = 0;
        if (score) {
            value = estimate(p);
            if (ok) {
                const float v = scorer.o.value() + .025f * scorer.o.goal();
                value = v + .25f * (value - v) + shallowValue(p);
            }
        }
        if (style == 0 && ok) {
            const int j = scorer.o.best();
            a = j < 0 ? STOP : scorer.c.action(j);
        } else {
            auto opt = style == 2 ? narrowPlan(p) : base(p);
            opt.width = 8;
            opt.steps = 10;
            a = player.review(p, opt);
        }
        e = {key, value, a};
        return value;
    }

    float afterShuffle(const Public& p) {
        if (!p.active) return 1;
        int a;
        return assess(p, a, 0, true);
    }

    struct Path {
        u64 key[horizon + 1]{};
        float value[horizon + 1], result;
    };

    float test(World w, int a, const int* start, int style, Path& reference, bool save, int depth) {
        int pool[K];
        std::copy(start, start + K, pool);
        float sum = 0, weight = 1;
        auto& p = w.p;
        for (int t = 1; t <= depth; t++) {
            auto before = p.known;
            float expected = 0;
            const bool shuffle = a == SHUFFLE;
            if (shuffle) {
                // The first random shuffle can be unusually good or bad.
                // Estimate its expected value from two independent redraws.
                for (int j = 0; j < 2; ++j) {
                    World alt = w;
                    alt.rng.x ^= 0x9e3779b97f4a7c15ull * (j + 1);
                    if (alt.step(SHUFFLE)) expected += afterShuffle(alt.p) * .5f;
                }
            }
            if (!w.step(a)) return sum - weight * .004f * p.active;
            if (!p.active) return sum + weight;
            if (p.tray.n == 7 && !w.step(REVIVE)) return sum - weight * .004f * p.active;
            if (shuffle) {
                plainPool(w, pool);
                sum -= weight * .65f * (afterShuffle(p) - expected);
            } else if (a >= 0 && a < S) {
                Mask fresh{};
                for (int j = 0; j < W; j++) fresh.x[j] = p.known.x[j] & ~before.x[j];
                before = before & p.live;
                fresh.each([&](int j) {
                    if (p.color.test(j)) {
                        before.set(j);
                        return;
                    }
                    const int f = p.face[j];
                    assert(pool[f] > 0);
                    const float mul = p.ready.test(j) ? .83f : .92f;
                    sum -= weight * .95f * mul * exposure(p, before, j, pool);
                    --pool[f];
                    before.set(j);
                });
            }
            // After a redraw, equal public views can hide different layouts
            // even when they consumed the same number of random draws.
            const u64 key = w.world ? 0 : stateKey(p);
            if (save) {
                reference.key[t] = key;
                reference.value[t] = sum;
            } else if (key && reference.key[t] == key) {
                return sum + reference.result - reference.value[t];
            }
            const int kind = t == 1 || t % 5 == 0 ? 0 : style;
            const float rate = t == depth ? 1.f : t == 3 ? .07f : t == depth * 2 / 3 ? .235f : 0;
            const float y = assess(p, a, kind, rate > 0);
            if (a == STOP) return sum - weight * .004f * p.active;
            if (t == depth) return sum + weight * y;
            sum += rate * weight * y;
            weight *= 1 - rate;
        }
        return sum;
    }

    // Keep the incumbent at index zero. Equal candidates retain their
    // original order, including two copies of the same symbol.
    static void offer(Candidate* list, int& n, int limit, int action, float priority, float prior) {
        int pos = n;
        while (pos > 1 && priority > list[pos - 1].priority) {
            if (pos < limit) list[pos] = list[pos - 1];
            --pos;
        }
        if (pos < limit) {
            list[pos] = {action, priority, prior, 0, 0};
            if (n < limit) ++n;
        }
    }

    int otherRoute(const Public& p, int id, Candidate* list) const {
        const auto& routes = scorer.c;
        const auto& scores = scorer.o.logits;
        if (id < 0 || id >= routes.r || scores[id] < -1e8f || !compareRoutes(p)) return 0;
        const auto& current = routes.cards[id];
        const bool special = p.mode != Ordinary;
        const bool early = p.active > PileOpening::stop;
        float cutoff = early ? -.85f + .06f : -.85f;
        float prior = .65f;
        int limit = routeChoices;
        if (routes.counted) {
            // Try more alternatives when remaining stock can be estimated.
            // At six held cards, keep just the strongest challenger.
            limit = p.tray.n == 6 ? 2 : choices;
            cutoff = p.tray.n == 6 ? -.8f : -3.15f + (early ? .065f : 0);
            prior = 1.55f;
        }
        static_assert(routeChoices <= choices);
        int n = 1;
        list[0] = {routes.action(id), 0, 0, 0, 0};
        for (int i = 0; i < routes.r; ++i) {
            if (i == id || scores[i] < -1e8f || routes.cards[i].i == p.lastUndo) continue;
            if (current.direct && !routes.cards[i].direct) continue;
            const float gap = scores[i] - scores[id];
            if (special) {
                if (gap > .1f) offer(list, n, 2, routes.action(i), scores[i], 0);
            } else if (gap > cutoff) {
                offer(list, n, limit, routes.action(i), gap, prior * gap);
            }
        }
        if (n < 2) return 0;
        // A redraw or a missing layer can spoil the simulated path.
        // Require the highest-ranked alternative to clear a different face.
        if (special) {
            const auto& other = routes.cards[routes.idx(list[1].action)];
            if (!other.direct || other.f == current.f) return 0;
        }
        return n;
    }

    int propose(const Public& p, int original, Comparison& trial, bool byQuota = false) {
        trial.clear = false;
        scorer.byQuota = byQuota;
        if (!scorer.evaluate(p, piles, false)) return 0;
        scorer.byQuota = scorer.c.counted;
        const auto& routes = scorer.c;
        const int id = routes.idx(original);
        if (id < 0) return 0;
        auto* list = trial.moves;
        for (int f = 1; f <= kinds; ++f)
            if (routes.clear[f]) {
                trial.clear = true;
                return otherRoute(p, id, list);
            }
        if (!pressure(p)) return 0;

        auto standard = base(p), narrow = narrowPlan(p);
        standard.width = narrow.width = 19;
        standard.steps = narrow.steps = 13;
        const int first = routes.idx(player.review(p, standard));
        const int second = routes.idx(player.review(p, narrow));
        auto& scores = scorer.o.logits;
        if (scores[id] < -1e8f) return 0;
        list[0] = {original, 0, scores[id], 0, 0};
        if (first >= 0) scores[first] += 1.05f;
        if (second >= 0) scores[second] += .55f;
        const int best = scorer.o.best();
        if (best < 0) return 0;
        const float cutoff = scores[best] - 7;
        int n = 1;
        for (int i = 0; i < options + 3; ++i) {
            if (i == id || scores[i] < -1e8f) continue;
            if (i != first && i != second && scores[i] < cutoff) continue;
            const int b = routes.action(i);
            if (b == p.lastUndo || (b < 0 && !Solver::legalItem(p, b, true))) continue;
            const float priority = scores[i] + (i == first ? 4 : 0);
            const float prior = scores[i] - (i == first ? 1.05f : 0) - (i == second ? .55f : 0);
            offer(list, n, choices, b, priority, prior);
        }
        return n;
    }

    // Return a winning index, zero to retain the incumbent, or -1 to
    // continue sampling. Every surviving option uses the same draws as
    // the incumbent, including the paired differences used by error().
    static int narrow(Candidate* list, int n, int tries, bool clear, bool wide = false) {
        float diff[choices]{};
        int lead = 0;
        for (int j = 1; j < n; ++j) {
            const auto& x = list[j];
            if (x.dropped) continue;
            diff[j] = (x.total - list[0].total) / tries + policyScale * (x.prior - list[0].prior);
            if (diff[j] > diff[lead]) lead = j;
        }
        // Prune the wider shortlist more aggressively after each batch.
        const float floor = wide    ? std::max(.008f, .46f * diff[lead])
                            : clear ? std::max(.004f, .31f * diff[lead])
                                    : std::max(.003f, .30f * diff[lead]);
        const float scale = wide ? .64f : clear ? 1.19f : 1.2f;
        int alive = 0;
        for (int j = 1; j < n; ++j) {
            auto& x = list[j];
            if (x.dropped) continue;
            const float upper = diff[j] + scale * x.error(list[0], tries);
            x.dropped = clear ? upper <= floor : upper < floor;
            if (!x.dropped) ++alive;
        }
        if (!alive) return 0;
        if (clear && alive == 1 && lead && diff[lead] - 3.f * list[lead].error(list[0], tries) > .008f)
            return lead;
        return -1;
    }

    struct Limits {
        int draws;
        float margin, penalty;
    };

    static Limits limits(const Public& p, bool clear, bool wide) {
        if (!clear) return {samples, threshold, uncertainty};
        if (p.mode != Ordinary) return {specialSamples, specialThreshold, specialUncertainty};
        if (wide) return {p.tray.n == 6 ? 12 : routeSamples, .0049f, .76f};
        return {routeSamples, routeThreshold, routeUncertainty};
    }

    int recommend(const Public& p, int original, bool byQuota = false, bool keepShallow = false) {
        conserve = keepShallow && p.mode == Ordinary && shallow.any();
        if (original == SHUFFLE || !applies(p)) return original;
        Comparison trial;
        const int n = propose(p, original, trial, byQuota);
        if (n < 2 || !stock.fit(p, true)) return original;
        auto* list = trial.moves;
        static_assert(routeSteps <= horizon);
        const bool special = p.mode != Ordinary;
        const bool wide = trial.clear && scorer.byQuota;
        const auto [budget, margin, penalty] = limits(p, trial.clear, wide);
        const int depth = trial.clear ? routeSteps : horizon;
        Stream stream{0x9e3779b97f4a7c15ull * 64885 + 0xf7009c0b7932b9dfull * u64(3 + p.tray.n + p.active)};
        Pattern batch;
        epoch += 0x9e3779b97f4a7c15ull;
        int tries = 0;
        for (int i = 0; i < budget; ++i) {
            World w;
            if (!w.make(p, stream, stock, batch)) continue;
            int pool[K];
            plainPool(w, pool);
            Path reference{};
            for (int j = 0; j < n; ++j) {
                auto& x = list[j];
                if (x.dropped) continue;
                const float y = test(w, x.action, pool, i % 3, reference, j == 0, depth);
                if (!j) reference.result = y;
                const float d = y - reference.result;
                x.squares += d * d;
                x.total += y;
            }
            ++tries;
            // Under pressure keep all options for the first eight draws.
            // Redraws and payout holes warrant a full route comparison.
            if (tries < budget && tries % 4 == 0 && (trial.clear ? !special : tries >= 8)) {
                const int winner = narrow(list, n, tries, trial.clear, wide);
                if (winner >= 0) return list[winner].action;
            }
        }
        if (tries < 2) return original;
        float high = list[0].total / tries + policyScale * list[0].prior + margin;
        int best = original;
        for (int j = 1; j < n; j++) {
            const auto& x = list[j];
            if (x.dropped) continue;
            const float se = x.error(list[0], tries);
            const float v = x.total / tries + policyScale * x.prior - penalty * se;
            if (v > high) {
                high = v;
                best = x.action;
            }
        }
        return best;
    }
};
} // namespace tiles::mapped::alternatives
