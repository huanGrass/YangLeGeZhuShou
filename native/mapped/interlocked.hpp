#pragma once
#include "decision.hpp"
#include "symbol.hpp"
#include "reveal_value.hpp"

namespace tiles::mapped::interlocked {

// Between the opening and 96 remaining cards compare a few close routes.
// From 165 down to 21 reserve a larger search for a near-full tray when a
// transfer or other tool could buy space and no known triple fits.
struct Search {
    static bool maySpend(const Public& p) {
        const auto& m = p.items;
        return p.tray.n >= 4 && p.tray.n < 7 &&
               (m.revive || m.move || m.shuffle || (m.undo && p.undo >= 0));
    }
    static bool compareTiles(const Public& p) { return p.active > 93 && p.tray.n <= 5; }
    static bool applies(const Public& p, bool paired) {
        return paired && p.mode == Ordinary && p.active >= 21 && p.active <= PileOpening::stop &&
               (compareTiles(p) || maySpend(p));
    }
    static bool lastMoveApplies(const Public& p) {
        const auto& m = p.items;
        return p.mode == Ordinary && m.move && !m.revive && !m.undo && !m.shuffle &&
               p.active >= 21 && p.active <= PileOpening::stop && p.tray.n >= 3 && p.tray.n <= 6;
    }

    struct Settings {
        static constexpr int depth = 20, width = 10, branch = 5, lookahead = 10;
        static constexpr float prior = .22f, referenceBonus = .003f, policyWeight = .33f;
    };
    static constexpr float priorScale = .33f;
    // Compact comparisons still include the original proposal and all
    // eligible rivals. Give each surviving choice the same four draws
    // before pruning. The limits never depend on the device clock.
    struct Limits {
        int depth, width, lookahead;
        int nodes, draws, batch;
        float prior, confidence;
    };
    static constexpr Limits compactLimits{16, 7, 8, 650, 16, 4, 4.f, 1.10f};
    static_assert(compactLimits.depth <= Settings::depth);
    Limits limits{};
    bool urgent = false, itemBranch = false;

    Competent player;
    Proposals propose;
    ChainSearch chains;
    Vista vista;
    RevealEffect effect;
    Agent agent;
    struct Pick {
        int a;
        float priority, bonus;
    };
    Pick moves[64];
    int count;
    static constexpr int N = Settings::branch;
    int budget;
    void offer(int a, float rank, float bonus = 0) {
        if (a == STOP || a == -1) return;
        for (int j = 0; j < count; j++) {
            if (moves[j].a == a) {
                moves[j].priority += rank;
                moves[j].bonus += bonus;
                return;
            }
        }
        if (count < 64) moves[count++] = {a, rank, bonus};
    }
    struct Entry {
        u64 key;
        int a;
        float value;
        bool scored;
    };
    static constexpr int slots = 4096;
    Entry table[slots];
    Symbols symbols;
    // Evaluate only what a player could observe at the simulated turn.
    // Combine predicted completion, progress and short-term survival.
    float outcome(const Public& p, bool& encoded) {
        Input in{};
        encoded = symbols.encode(p, in);
        if (!encoded) return p.active > 12 ? -.0029f * p.active : baseValue(p);
        float z[12];
        sym().eval(in, z);
        auto q = logistic;
        float v = 0.32f * q(z[0]) + (1.f - 0.32f) * q(z[1]);
        float stable = (q(z[4]) + 1.25f * q(z[5]) + .75f * q(z[6])) / 3.f;
        return v - 0.074f * z[2] + 0.021f * (.25f * z[8] + .4f * z[9] + .35f * z[10] - .5f) +
               0.026f * (stable - 1.f);
    }
    float balance(const Public& p) {
        const float t = std::clamp((p.active - 18.f) / 27.f, 0.f, 1.f);
        const float excess =
            std::max(0.f, std::abs(symbols.center[0] - symbols.center[1]) - 2.f - .060f * p.active);
        const float loose = symbols.loose - .125f * p.active;
        const float known = p.known.count() + symbols.buffer - std::min(28.f, 16.f + .12f * p.active);
        const float bias = urgent ? .0036f * loose + .0009f * known - .003f * excess
                                  : .0058f * loose + .0026f * known - .0049f * excess;
        return t * std::clamp(bias, -.14f, .09f);
    }
    float score(const Public& p) {
        if (!p.active) return 1.f;
        bool encoded;
        const float weight = urgent ? .72f : .82f;
        float v = weight * outcome(p, encoded);
        v += (1.f - weight) * baseValue(p);
        if (encoded && p.active > 18) v += balance(p);
        return v;
    }
    float baseValue(const Public& p) {
        if (!p.active) return 1;
        float x[E];
        vista.encode(p, x);
        return model::weights().outcome.evaluate(x);
    }

    // The standard planner considers some visible chains the small
    // policy omits. Their estimated gain affects only the shortlist and
    // prior. Each retained action is evaluated on the same hypotheses.
    void addRankedTiles(const Public& p, int suggested) {
        if (suggested < 0 || !propose.options(p, suggested, base(p))) return;
        float c[CG], s[RankModel::first], x[CF];
        propose.state(p, c);
        auto& rank = model::weights().rank;
        rank.prepare(c, s);
        int end = std::min(propose.count, 10);
        float first = 0, forecast[10]{};
        chains.estimate(p, propose, end, forecast);
        for (int i = 0; i < end; i++) {
            int j = propose.proposal[i];
            float gap = propose.priors.score - propose.priors.best[j];
            if (i && gap > 128) continue;
            int move = propose.planner.d.t[j].site;
            // With four or five slots occupied, new proposals must
            // keep a visible triple reachable when one already fits.
            if (move != suggested && p.tray.n >= 4 && agent.certain) {
                bool reachable = false;
                for (int k = 0; k < agent.size; ++k) reachable |= agent.outcome(k) == move;
                if (!reachable) continue;
            }
            propose.describe(p, j, x, 12);
            float value = rank.score(s, x);
            if (!i) first = value;
            float d = std::clamp(value - first, -.08f, .05f);
            bool found = false;
            for (int k = 0; k < count; k++) found |= moves[k].a == move;
            if (!found && d < -.023f && !forecast[i]) continue;
            offer(move, .65f * d + .70f * forecast[i] - (found ? 0.f : .022f),
                  Settings::prior * d + .65f * forecast[i] - (found ? 0.f : .003f));
        }
    }

    int recommend(const Public& p, int suggested, Solver& fallback, bool lastMove = false,
                  ReviewScores* report = nullptr, bool compact = false) {
        agent.verticalAxis = symbols.verticalAxis = PileOpening::verticalAxis(*p.g);
        if (!agent.options(p)) return fallback.decide(p, suggested, report);
        // With only a transfer left, compare tiles even at three slots and
        // below 96 cards. Solver::legalItem still requires four for MOVE.
        urgent = (lastMove || maySpend(p)) && !agent.certain;
        const bool wideChoice = p.tray.n <= 3 || agent.size >= 3 || !agent.certain;
        const bool compare = lastMove ? p.tray.n <= 5 : compareTiles(p);
        if (!urgent && !(compare && wideChoice)) return fallback.decide(p, suggested, report);
        if (agent.size == 1 && agent.outcome(0) == suggested) return suggested;
        agent.extract(p, agent.here);
        int n = agent.candidates;
        float q[policyOptions];
        weights().actor.predict(agent.here, n, q);
        const int best = int(std::max_element(q, q + n) - q);
        int predicted = agent.action(best);

        // The original action is always included. When no visible triple
        // fits, compare item use with uncovering another card.
        int referenceIndex = -1;
        for (int i = 0; i < n; i++)
            if (agent.action(i) == suggested) referenceIndex = i;
        const float referenceScore = referenceIndex < 0 ? q[best] - 1 : q[referenceIndex];
        count = 0;
        offer(suggested, 100, Settings::referenceBonus);
        for (int i = 0; i < n; i++) {
            int a = agent.action(i);
            if (a < 0 && !urgent) continue;
            float d = std::clamp(q[i] - q[best], -12.f, 0.f);
            float penalty = .006f * std::clamp(q[i] - referenceScore, -6.f, 4.f);
            float strength = Settings::policyWeight * penalty;
            float urgency = a < 0 ? .027f : 0;
            if (i == best || d > -8 || urgency || a == agent.basis)
                offer(a, d * .007f + urgency + .004f * (a == agent.basis), strength);
        }
        // Keep a transfer available while a revive can still absorb a
        // mistake at four. A near-full tray can warrant an earlier move.
        if (urgent)
            for (int item : {MOVE, UNDO, SHUFFLE}) {
                if (item == MOVE && p.items.revive && p.tray.n < 5) continue;
                if (Solver::legalItem(p, item, true)) offer(item, .014f, item == UNDO ? .0009f : 0.f);
            }
        addRankedTiles(p, suggested);
        for (int i = 1; i < std::min(count, Settings::branch); i++) {
            int j = i;
            for (int k = i + 1; k < count; k++)
                if (moves[k].priority > moves[j].priority) j = k;
            std::swap(moves[i], moves[j]);
        }
        count = std::min(count, urgent ? Settings::branch : 3);
        while (count > 1 && moves[count - 1].priority < -.035f && moves[count - 1].a != predicted) --count;
        if (count == 1) return suggested;
        if ((p.tray.n < 4 || agent.certain) && count > 2 && predicted == suggested &&
            moves[2].priority < -.006f)
            count = 2;
        return assess(p, suggested, report, compact && urgent && !lastMove);
    }
    // Share work only within this recommendation, distinguishing
    // different follow-up strategies at an otherwise equal position.
    enum Style { Narrow, Standard, Conservative, Learned = 4 };
    float continuation(const Public& p, int& a, int step, Style style, bool rate, u64 state) {
        Style mode = style;
        if (step <= (urgent ? 2 : 1)) mode = Learned;
        const auto key = state ^ (0x46bdeba07f55ull * mode);
        auto& e = table[key % slots];
        if (e.key != key || key == 0) {
            e = {key, STOP, 0, false};
            if (p.active) {
                ++budget;
                if (mode == Learned)
                    e.a = agent.select(p);
                else if (mode == Narrow) {
                    auto opt = narrowPlan(p);
                    opt.width = limits.width;
                    opt.steps = std::min(limits.lookahead, p.active);
                    e.a = player.review(p, opt);
                } else {
                    auto opt = base(p);
                    opt.width = limits.width;
                    opt.steps = std::min(limits.lookahead, p.active);
                    if (mode == Conservative) {
                        opt.steps = std::min(limits.lookahead + 2, p.active);
                        opt.transfer = false;
                        opt.debt = -.94f;
                    }
                    e.a = player.review(p, opt);
                }
            }
            if (e.a == STOP) {
                e.value = p.active ? -.0029f * p.active : 1.f;
                e.scored = true;
            }
        }
        if (rate && !e.scored) {
            e.value = score(p);
            e.scored = true;
        }
        a = e.a;
        return e.value;
    }
    static void countPool(const World& w, int* pool) {
        std::fill(pool, pool + K, 0);
        auto& p = w.p;
        Mask unknown;
        for (int i = 0; i < W; i++) unknown.x[i] = p.live.x[i] & ~p.known.x[i];
        unknown.each([&](int j) { ++pool[w.hidden[j]]; });
    }
    // The first surviving choice stores the states on its path.
    // If another reaches the same state on the same draw and turn,
    // reuse the rest including all future reveal corrections.
    struct Path {
        u64 key[Settings::depth + 1]{};
        float prefix[Settings::depth + 1]{};
        float result = 0;
        bool first = true;
    };
    static u64 order(const Public& p) {
        u64 v = 1;
        for (int i = 0; i < p.tray.n; i++) v = v * 32 + p.tray.face[i];
        return v * 0x2545f4914f6cdd1dull;
    }
    float redraw(const World& w) {
        constexpr int alternatives = 4;
        float sum = 0;
        World alt;
        for (int i = 0; i < alternatives; i++) {
            alt = w;
            alt.rng.x ^= 0x9e3779b97f4a7c15ull * (i + 13);
            if (!alt.step(SHUFFLE)) return 0.f;
            sum += score(alt.p);
        }
        return sum / alternatives;
    }
    // Unlike the base planner, the symbol encoder uses the first
    // three tray positions even after both transfers. It also looks at
    // the last taken face and previously cleared sets.
    static u64 positionKey(const Public& p) {
        u64 state = quickHash(p);
        u64 c;
        std::memcpy(&c, p.used + 1, sizeof(c));
        state = (state ^ c) * 0x2545f4914f6cdd1dull;
        std::memcpy(&c, p.used + 9, sizeof(c));
        state = (state ^ c) * 0x27bb2ee687b0b0fdull;
        if (!p.items.undo)
            state ^= u64(1 + p.undo + (p.undo >= 0 ? R * p.undoFace : 0)) * 0x46bdeba07f55ull;
        if (!p.items.move && !p.items.revive) state ^= order(p);
        return state;
    }

    // Compare a redraw to other hypothetical shuffles. For a tile
    // choice, process the new observations one by one, without using
    // any of them to choose the action that exposed them.
    bool advance(World& w, int a, int* pool, float weight, float& correction) {
        auto& p = w.p;
        auto old = p.known;
        float next = a == SHUFFLE ? redraw(w) : 0;
        if (!w.step(a) || (p.tray.n == 7 && !w.step(REVIVE))) return false;
        if (a == SHUFFLE) {
            countPool(w, pool);
            correction += weight * 0.74f * (score(p) - next);
        } else if (a >= 0 && a < S) {
            Mask fresh{};
            for (int i = 0; i < W; i++) fresh.x[i] = p.known.x[i] & ~old.x[i];
            old = old & p.live;
            fresh.each([&](int j) {
                const bool ready = p.ready.test(j);
                const float scale = itemBranch ? (ready ? .908f : .986f) : (ready ? .64f : .73f);
                correction += weight * scale * effect.luck(p, old, j, pool);
                assert(pool[p.face[j]] > 0);
                --pool[p.face[j]];
                old.set(j);
            });
        }
        return true;
    }

    float checkpoint(int t) const {
        // The remaining weight is assigned to the final evaluation.
        if (urgent) {
            if (t == 6) return .16f;
            if (t == 11) return .32f;
            if (t == 16) return .26f;
        } else {
            if (t == 7) return .27f;
            if (t == 12) return .34f;
        }
        return 0.f;
    }

    // Track only the histogram of the simulated deck for centering.
    // The comparison policy receives Public and never sees this histogram.
    float sample(World w, int a, Style style, const int* shared, Path& path) {
        int pool[K];
        std::copy(shared, shared + K, pool);
        float weight = 1, partial = 0, correction = 0;
        auto& p = w.p;
        for (int t = 1;; t++) {
            if (!advance(w, a, pool, weight, correction)) return -.3f;
            bool last = t == limits.depth;
            const float take = checkpoint(t);
            const u64 state = positionKey(p);
            // Before the first shuffle, the position also determines
            // the unrevealed deck within this particular sample.
            const u64 tag = w.world ? 0 : state;
            if (path.first) {
                path.key[t] = tag;
                path.prefix[t] = partial - correction;
            } else if (tag && path.key[t] == tag) {
                return (partial - correction - path.prefix[t]) + path.result;
            }
            float v = continuation(p, a, t, style, last || take > 0, state);
            if (last || a == STOP) return partial + weight * v - correction;
            if (take > 0) {
                partial += take * v;
                weight -= take;
            }
        }
    }
    // Use fixed work limits. Drop a rival only at a batch boundary
    // using the variance of paired differences, not raw game variance.
    int assess(const Public& p, int suggested, ReviewScores* report, bool compact) {
        Inventory law;
        if (!law.fit(p, true) || law.left < 1) return suggested;
        Stream rng{0x9e3779b97f4a7c15ull * 87991 + 0x3243f6a8885a308dull * u64(3 + p.tray.n + p.active)};
        Pattern batch;
        budget = 0;
        std::fill(std::begin(table), std::end(table), Entry{});
        float total[N]{}, squares[N][N]{};
        // Allow more comparisons when an item would be consumed.
        int remaining = count;
        itemBranch = false;
        for (int i = 0; i < count; i++)
            if (moves[i].a < 0) itemBranch = true;
        limits = compact ? compactLimits
                         : Limits{urgent ? Settings::depth : 16, Settings::width, Settings::lookahead,
                                  !urgent ? 770 : itemBranch ? 3650 : 1480,
                                  !urgent ? 32 : itemBranch ? 80 : 48, 8, 7.f, 1.46f};
        bool done[N]{};
        for (int h = 1;; h++) {
            World root{};
            if (!root.make(p, rng, law, batch)) return suggested;
            int pool[K];
            countPool(root, pool);
            float scores[N]{};
            Path path{};
            // Rotate follow-up strategies across draws, keeping the
            // same strategy on both sides of each comparison.
            constexpr Style profiles[4] = {Narrow, Standard, Conservative, Learned};
            Style profile = profiles[h % 4];
            // continuation() still uses the learned policy for the first
            // two urgent moves, where a bad probe is hardest to recover.
            if (profile == Learned && compact) profile = Standard;
            if (!urgent && profile == Learned) profile = Narrow;
            for (int i = 0; i < count; i++)
                if (!done[i]) {
                    float v = sample(root, moves[i].a, profile, pool, path);
                    if (path.first) {
                        path.first = false;
                        path.result = v;
                    }
                    scores[i] = v;
                    total[i] += v;
                    for (int j = 0; j < i; j++)
                        if (!done[j]) {
                            float d = v - scores[j];
                            squares[j][i] = squares[i][j] += d * d;
                        }
                }
            if (h % limits.batch) continue;
            int best = -1;
            float high = -1e9f;
            float est[N];
            for (int i = 0; i < count; i++)
                if (done[i]) {
                    est[i] = std::numeric_limits<float>::quiet_NaN();
                } else {
                    float v = total[i] + moves[i].bonus * (limits.prior + priorScale * h);
                    est[i] = v;
                    if (v > high) {
                        best = i;
                        high = v;
                    }
                }
            // Compare only moves from the deciding batch, all on the same
            // draws. Include the last rival even if it is eliminated below.
            auto finish = [&]() {
                if (report)
                    for (int i = 0; i < count; i++)
                        report->set(moves[i].a, 100 * est[i] / h);
                return moves[best].a;
            };
            if (budget >= limits.nodes || h >= limits.draws) return finish();
            for (int i = 0; i < count; i++)
                if (!done[i] && best != i) {
                    float diff = total[best] - total[i];
                    float var = std::max(0.f, squares[best][i] - diff * diff / h);
                    if (high - est[i] > limits.confidence * std::sqrt(.012f + var) ||
                        (!squares[best][i] && h >= 16)) {
                        done[i] = true;
                        remaining--;
                    }
                }
            if (remaining == 1) return finish();
        }
    }
};

} // namespace tiles::mapped::interlocked
