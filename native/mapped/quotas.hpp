#pragma once
#include "board.hpp"

namespace tiles::mapped {
// The cloud palette and the screen's symbols have unrelated indexes.
// Assign a multiset of quota pairs to the sixteen local symbol numbers,
// including zero quotas for absent symbols. Sample the assignment anew
// for each hypothetical deal, never for a real observation.
struct QuotaPosterior {
    struct Group {
        int plain, rotating, copies, stride;
    } group[16];
    int groups, seen[K], colored[K], bolts;
    Mask fixed;
    double likelihood[K][16];
    std::vector<double> mass;

    bool fit(const Public& p, const int* known, const int* marked) {
        const auto& supply = p.g->supply;
        const int mode = supply.gold ? Lightning : supply.changes ? Color : Ordinary;
        if (!supply.present() || p.mode != mode) return false;
        int total = p.active, rotating = p.color.count();
        for (int f = 1; f < K; ++f) {
            total += p.used[f];
            rotating += p.colors[f];
            colored[f] = marked[f] + p.colors[f];
            seen[f] = known[f] + p.used[f] - colored[f];
            if (seen[f] < 0) return false;
        }
        // An award that removes three copies of an unknown symbol, or a
        // partial recording, can't account for the original supply.
        if (total != p.g->n || rotating != supply.changes || colored[17]) return false;
        fixed = {};
        // Before payout a covered timer is protected from a shuffle,
        // just as in World::remap. An exposed one might have expired
        // and moved. Its current face is then the only constraint.
        if (p.early()) {
            bool consistent = true;
            (supply.fixed & p.live).each([&](int i) {
                if (!p.items.shuffle && p.ready.test(i)) return;
                if (!p.known.test(i))
                    fixed.set(i);
                else if (p.face[i] != 17)
                    consistent = false;
            });
            if (!consistent) return false;
        }
        bolts = supply.gold - seen[17] - fixed.count();
        if (bolts < 0) return false;

        groups = 0;
        for (auto [n, r] : supply.pairs) {
            // Redraw and freeze rules currently support one rotating
            // triple per symbol. Other distributions use the old prior.
            if (r && r != 3) return false;
            int i = 0;
            while (i < groups && (group[i].plain != n - r || group[i].rotating != r)) ++i;
            if (i == groups) group[groups++] = {n - r, r, 0, 0};
            ++group[i].copies;
        }

        // Each group is one digit in a mixed-radix counter. Splitting
        // equal quotas can only increase its size, so 16 different
        // pairs give the largest table (65,536 doubles).
        int states = 1;
        for (int j = 0; j < groups; j++) {
            group[j].stride = states;
            states *= group[j].copies + 1;
        }
        assert(states <= (1 << 16));
        for (int f = 1; f <= 16; f++) {
            // Observing k distinct regular copies has relative likelihood
            // q!/(q-k)!. Divide by the largest such value in this row.
            const bool changes = colored[f] || ((p.shown >> f) & 1);
            int high = -1;
            for (int j = 0; j < groups; j++)
                if (!changes || group[j].rotating) high = std::max(high, group[j].plain);
            if (high < seen[f] || colored[f] > 3) return false;
            for (int j = 0; j < groups; ++j) {
                auto& g = group[j];
                double v = 0;
                if (g.plain >= seen[f] && (!changes || g.rotating)) {
                    v = 1;
                    for (int k = 0; k < seen[f]; ++k) v *= double(g.plain - k) / (high - k);
                }
                likelihood[f][j] = v;
            }
        }
        // A counter with f assigned quotas represents all assignments to
        // the first f symbols. Equal quotas are indistinguishable.
        mass.resize(states);
        mass[0] = 1;
        int digit[16]{}, f = 0;
        for (int i = 1; i < states; ++i) {
            ++f;
            for (int j = 0; ++digit[j] > group[j].copies; ++j) {
                f -= group[j].copies;
                digit[j] = 0;
            }
            assert(f >= 1 && f <= 16);
            double sum = 0;
            for (int j = 0; j < groups; j++)
                if (digit[j]) sum += likelihood[f][j] * mass[i - group[j].stride];
            mass[i] = sum;
        }
        return mass.back() > 0;
    }

    template <class Random> bool draw(Random& r, int* plain, int* rotating) const {
        int remaining[16];
        for (int j = 0; j < groups; ++j) remaining[j] = group[j].copies;
        int state = int(mass.size()) - 1;
        for (int f = 16; f > 0; --f) {
            double value = double(r.next()) * 0x1.0p-32 * mass[state];
            int selected = -1;
            for (int j = 0; j < groups; ++j) {
                if (!remaining[j]) continue;
                const double w = likelihood[f][j] * mass[state - group[j].stride];
                if (w > 0) selected = j;
                value -= w;
                if (value < 0) break;
            }
            if (selected < 0) return false;
            auto& g = group[selected];
            plain[f] = g.plain - seen[f];
            rotating[f] = g.rotating - colored[f];
            --remaining[selected];
            state -= g.stride;
        }
        plain[17] = bolts;
        return state == 0;
    }
};

// In a balanced ordinary deck, every symbol has the same base count
// and some symbols get one extra triple. The scorer needs a marginal
// probability per symbol, including for symbols not encountered yet.
struct BalancedEstimate {
    float extra[K], unseen[K];

    bool fit(const Public& p, const int* visible) {
        const auto& supply = p.g->supply;
        const int low = supply.baseCount(p.g->n);
        if (!low || p.mode != Ordinary || visible[17] || p.used[17]) return false;

        int left = p.g->n / 3 % supply.kinds;
        int size = p.active, unknown = 0, n = 0;
        int seen[K], symbol[16];
        double odds[16];
        for (int f = 1; f <= 16; ++f) {
            size += p.used[f];
            const int used = seen[f] = visible[f] + p.used[f];
            if (used < 0 || used > low + 3) return false;
            if (!used) {
                ++unknown;
            } else if (used > low) {
                if (--left < 0) return false;
                extra[f] = 1;
                unseen[f] = float(low + 3 - used);
            } else {
                // Likelihood ratio of seeing this many copies when the
                // symbol has low+3 rather than low cards.
                const double a = low - used, b = low;
                odds[n] = (b + 1) * (b + 2) * (b + 3) / ((a + 1) * (a + 2) * (a + 3));
                symbol[n++] = f;
            }
        }
        const int missing = unknown - (16 - supply.kinds);
        if (size != p.g->n || missing < 0) return false;
        for (int j = 0; j < missing; ++j) {
            odds[n] = 1;
            symbol[n++] = 0;
        }
        if (left > n) return false;

        // ways[i][k] is the total weight of assigning k extra triples
        // among the first i symbols. Differentiate that recurrence
        // backwards once to obtain all inclusion probabilities.
        double ways[17][17]{}, backward[17]{};
        ways[0][0] = 1;
        for (int i = 0; i < n; ++i) {
            ways[i + 1][0] = 1;
            for (int k = 1; k <= std::min(i + 1, left); ++k)
                ways[i + 1][k] = ways[i][k] + odds[i] * ways[i][k - 1];
        }
        backward[left] = 1 / ways[n][left];
        double unlabelled = 0;
        for (int i = n - 1; i >= 0; --i) {
            double prob = 0;
            for (int k = 1; k <= std::min(i + 1, left); ++k) {
                const double add = backward[k] * odds[i];
                prob += add * ways[i][k - 1];
                backward[k - 1] += add;
            }
            if (const int f = symbol[i]) {
                extra[f] = float(prob);
                unseen[f] = float(low - seen[f] + 3 * prob);
            } else {
                unlabelled += prob;
            }
        }
        // An as-yet unseen screen label can also be absent from the deck.
        for (int f = 1; f <= 16; ++f) {
            if (!seen[f]) {
                extra[f] = float(unlabelled / unknown);
                unseen[f] = float((low * missing + 3 * unlabelled) / unknown);
            }
        }
        return true;
    }
};
} // namespace tiles::mapped
