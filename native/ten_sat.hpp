#pragma once
#include "ten_route.hpp"
#include <algorithm>
#include <vector>
#include <cstdlib>

namespace ten::high {

// A bounded, per-opening SAT search. Literals 1..160 stand for removing
// a cell, and 161 onward for selecting a group. Negative literals negate
// that decision. The only cardinality constraint counts uncovered cells.
class Solver {
    using List = std::vector<int>;
    struct Edge {
        int to, why;
    };
    static constexpr int choice = -1, budget = -2;
    int n, maxLost;
    std::vector<List> watch;
    std::vector<std::vector<Edge>> edges;
    // Zero-terminated clauses. References are offsets, even after a resize.
    List data, trail, levels, reason, depth, values, phase, seen, learn, lost;
    std::vector<double> score;
    int head = 0;
    double step = 1;
    bool ok = true;

    int value(int p) const { return p > 0 ? values[p] : -values[-p]; }

    void imply(int p, int why) {
        int x = std::abs(p);
        depth[x] = int(levels.size());
        values[x] = p > 0 ? 1 : -1;
        reason[x] = why;
        trail.push_back(p);
        if (p < 0 && x <= 160) lost.push_back(x);
    }

    // A binary clause gives two direct implications. For longer clauses,
    // only reconsider one when one of its first two literals becomes false.
    int propagate() {
        for (;;) {
            while (head < int(trail.size())) {
                int p = trail[head++];
                for (auto e : edges[n + p]) {
                    if (value(e.to) < 0) return e.why;
                    if (!value(e.to)) imply(e.to, e.why);
                }
                auto &w = watch[n + p];
                for (int i = 0; i < int(w.size());) {
                    int at = w[i];
                    int *c = &data[at];
                    if (c[0] == -p) std::swap(c[0], c[1]);
                    int q = c[0];
                    if (value(q) > 0) {
                        i++;
                        continue;
                    }
                    int j = 2;
                    while (c[j] && value(c[j]) < 0) j++;
                    if (c[j]) {
                        std::swap(c[1], c[j]);
                        watch[n - c[1]].push_back(at);
                        w[i] = w.back();
                        w.pop_back();
                    } else {
                        if (value(q) < 0) return at;
                        imply(q, at);
                        i++;
                    }
                }
            }
            if (int(lost.size()) > maxLost) return budget;
            // Once the allowance is exhausted, all remaining cells must go.
            if (int(lost.size()) == maxLost)
                for (int x = 1; x <= 160; x++)
                    if (!values[x]) imply(x, budget);
            if (head == int(trail.size())) return choice;
        }
    }

    void back(int level) {
        if (level == int(levels.size())) return;
        int stop = levels[level];
        while (int(trail.size()) > stop) {
            int p = trail.back(), x = std::abs(p);
            trail.pop_back();
            if (p < 0 && x <= 160) lost.pop_back();
            phase[x] = values[x];
            values[x] = 0;
        }
        levels.resize(level);
        head = std::min(head, stop);
    }

    // Resolve backwards to the first unique implication point. Keep the
    // conflicting combination as a clause and undo only the affected levels.
    bool resolve(int at) {
        if (levels.empty()) return false;
        learn.clear();
        learn.push_back(0);
        int todo = 0, i = int(trail.size()), p = 0, level = 0;
        auto mark = [&](int q) {
            int x = std::abs(q);
            if (!depth[x] || seen[x] || x == std::abs(p)) return;
            score[x] += step;
            seen[x] = 1;
            if (depth[x] == int(levels.size()))
                todo++;
            else {
                learn.push_back(q);
                if (depth[x] > level) {
                    level = depth[x];
                    std::swap(learn.back(), learn[1]);
                }
            }
        };
        for (;;) {
            if (at >= 0) {
                for (int j = at; data[j]; j++) mark(data[j]);
            } else if (at == budget) {
                for (int q : lost) mark(q);
            } else
                return false;
            if (!todo) return false;
            do {
                p = trail[--i];
            } while (!seen[std::abs(p)]);
            int x = std::abs(p);
            seen[x] = 0;
            if (!--todo) break;
            at = reason[x];
        }
        for (int q : learn) seen[std::abs(q)] = 0;
        learn[0] = -p;
        back(level);
        int why = add(learn);
        if (why >= 0) imply(-p, why);
        step /= .97;
        if (step > 1e60) {
            for (auto &v : score) v *= 1e-60;
            step *= 1e-60;
        }
        return true;
    }

  public:
    Solver(int groups, int goal)
        : n(160 + groups), maxLost(160 - goal), watch(2 * n + 1), edges(2 * n + 1), reason(n + 1),
          depth(n + 1), values(n + 1), phase(n + 1, -1), seen(n + 1), score(n + 1) {
        data.reserve(128 * n);
        trail.reserve(n);
    }
    void prefer(int x) { phase[x] = 1; }
    bool selected(int x) const { return values[x] > 0; }
    bool withinBounds() const { return ok && data.size() < 1000000; }

    void root(int p) {
        if (!value(p))
            imply(p, choice);
        else if (value(p) < 0)
            ok = false;
    }
    int pair(int a, int b) {
        int at = int(data.size());
        data.push_back(a);
        data.push_back(b);
        data.push_back(0);
        edges[n - a].push_back({b, at});
        edges[n - b].push_back({a, at});
        return at;
    }
    int add(const List &clause) {
        if (clause.size() < 2) {
            if (clause.empty())
                ok = false;
            else
                root(clause[0]);
            return choice;
        }
        int a = clause[0], b = clause[1];
        if (clause.size() == 2) return pair(a, b);
        int at = int(data.size());
        data.insert(data.end(), clause.begin(), clause.end());
        data.push_back(0);
        watch[n - a].push_back(at);
        watch[n - b].push_back(at);
        return at;
    }
    void exclude(const List &cut) {
        back(0);
        add(cut);
        head = 0;
    }
    bool solve(Clock::time_point stop) {
        unsigned iteration = 0;
        while (withinBounds()) {
            // On Android reading the clock can cost more than propagation.
            if (iteration++ % 32 == 0 && Clock::now() >= stop) return false;
            int at = propagate();
            if (at != choice) {
                if (!resolve(at)) return false;
                continue;
            }
            int x = 0;
            double most = -1;
            for (int k = 1; k <= n; k++)
                if (!values[k] && score[k] > most) {
                    most = score[k];
                    x = k;
                }
            if (!x) return true;
            levels.push_back(int(trail.size()));
            imply(phase[x] * x, choice);
        }
        return false;
    }
};
} // namespace ten::high
