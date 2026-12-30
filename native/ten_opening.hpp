#pragma once
#include "ten_sat.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>
#include <cstdint>
namespace ten::high {
using std::vector;
constexpr int goal = 139;
// Three words cover all 160 cell positions of a board.
struct Cells {
    uint64_t v[3]{};
    void add(int i) { v[i / 64] |= uint64_t(1) << (i % 64); }
    bool has(int i) const { return (v[i / 64] >> (i % 64)) & 1; }
    Cells operator|(const Cells &b) const { return {v[0] | b.v[0], v[1] | b.v[1], v[2] | b.v[2]}; }
    Cells operator-(const Cells &b) const {
        return {v[0] & ~b.v[0], v[1] & ~b.v[1], v[2] & ~b.v[2]};
    }
    bool touches(const Cells &b) const {
        return (v[0] & b.v[0]) | (v[1] & b.v[1]) | (v[2] & b.v[2]);
    }
    bool any() const { return v[0] | v[1] | v[2]; }
    int size() const {
        int result = 0;
        for (auto word : v)
            while (word) {
                word &= word - 1;
                ++result;
            }
        return result;
    }
    int pop() {
        int n = v[0] ? 0 : v[1] ? 1 : 2;
        int i = 64 * n;
#if defined(_MSC_VER) && !defined(__clang__)
        for (uint64_t w = v[n]; !(w & 1); w >>= 1) ++i;
#else
        i += __builtin_ctzll(v[n]);
#endif
        v[n] &= v[n] - 1;
        return i;
    }
};
struct Group {
    Cells members, rect, need;
    Move move;
};
using Owners = std::array<vector<int>, 160>;
inline Owners index(const vector<Group> &groups) {
    Owners owners;
    for (int i = 0; i < int(groups.size()); i++) {
        auto x = groups[i].members;
        while (x.any()) owners[x.pop()].push_back(i);
    }
    return owners;
}
// Try compact pairs, aligned triples and narrow triples that spend a
// surplus large digit. This pass finds witnesses, never an upper bound.
inline vector<Group> candidates(const Grid &board, const int *counts, Clock::time_point stop) {
    int surplus = 6;
    for (int i = 7; i < 10; i++)
        if (counts[i] - counts[10 - i] > counts[surplus] - counts[10 - surplus]) surplus = i;
    vector<Group> groups;
    groups.reserve(2048);
    auto neighbors = [](int i, int j) {
        return std::abs(i % 10 - j % 10) + std::abs(i / 10 - j / 10) == 1;
    };
    for (int i = 0; i < 159; i++) {
        if (groups.size() > 3000 || (i % 16 == 0 && Clock::now() >= stop)) return {};
        for (int j = i + 1; j < 160; j++) {
            int z = 10 - board[i] - board[j];
            if (z < 0) continue;
            int l = std::min(i % 10, j % 10), r = std::max(i % 10, j % 10);
            auto add = [&](int x, int y, int k) {
                Group g{};
                int a = i / 10 * 10 + x, b = k / 10 * 10 + y;
                g.members.add(i);
                g.members.add(j);
                g.members.add(k);
                for (int p = a; p <= b; p += 10)
                    for (int q = p; q <= p + y - x; q++) g.rect.add(q);
                g.need = g.rect - g.members;
                g.move = {a, b, k == j ? 2 : 3, (y - x + 1) * (k / 10 - i / 10 + 1)};
                groups.push_back(g);
            };
            if (z == 0) {
                int w = r - l + 1, h = j / 10 - i / 10 + 1;
                if (w * h <= 48 && std::min(w, h) <= 6) add(l, r, j);
                continue;
            }
            if (r - l > 1 && j / 10 - i / 10 > 1) continue;
            for (int k = j + 1; k < 160; k++)
                if (board[k] == z) {
                    int x = std::min(l, k % 10), y = std::max(r, k % 10), w = y - x + 1,
                        h = k / 10 - i / 10 + 1;
                    if (std::min(w, h) == 1 ||
                        (std::min(w, h) == 2 && w * h <= 12 &&
                         (board[i] == surplus || board[j] == surplus || z == surplus) &&
                         (neighbors(i, j) || neighbors(i, k) || neighbors(j, k))))
                        add(x, y, k);
                }
        }
    }
    return groups;
}
// For each rectangle, every non-member must have an earlier removal.
// If only one such removal is possible, inherit its dependencies.
inline void simplify(vector<Group> &groups, int passes, Clock::time_point stop) {
    for (int pass = 0; pass < passes; pass++) {
        int count = int(groups.size());
        Cells possible{};
        bool again = true;
        while (again) {
            int n = possible.size();
            for (auto &g : groups)
                if (!(g.need - possible).any()) possible = possible | g.members;
            again = possible.size() != n;
        }
        groups.erase(std::remove_if(groups.begin(), groups.end(),
                                    [&](auto &g) { return (g.need - possible).any(); }),
                     groups.end());
        auto own = index(groups);
        vector<Group> next;
        next.reserve(groups.size());
        bool changed = false;
        int checked = 0;
        for (auto g : groups) {
            if ((checked++ % 256) == 0 && Clock::now() >= stop) {
                groups.clear();
                return;
            }
            Cells todo = g.need;
            bool ok = true;
            while (todo.any() && ok) {
                int c = todo.pop(), only = -1;
                for (int k : own[c]) {
                    const auto &p = groups[k];
                    if ((p.need | p.members).touches(g.members)) continue;
                    if (only >= 0) {
                        only = -2;
                        break;
                    }
                    only = k;
                }
                if (only == -1) ok = false;
                if (only >= 0) {
                    auto extra = (groups[only].members | groups[only].need) - g.need;
                    if (extra.any()) {
                        changed = true;
                        todo = todo | extra;
                        g.need = g.need | extra;
                    }
                }
            }
            if (ok) next.push_back(g);
        }
        groups.swap(next);
        if (!changed && count == int(groups.size())) break;
    }
}
// Rank large digits by the number and difficulty of their possible
// groups. A dense neighborhood or column makes a digit harder to reach.
struct Domain {
    vector<Group> groups;
    Domain(const Grid &board, Clock::time_point stop) {
        int count[10]{};
        double mobility[160]{};
        for (auto d : board) count[d]++;
        groups = candidates(board, count, stop);
        simplify(groups, 1, stop);
        if (groups.empty()) return;
        for (auto &g : groups) {
            double n = g.need.size() + 1;
            double weight = 1.0 / (n * std::sqrt(n));
            auto m = g.members;
            while (m.any()) mobility[m.pop()] += weight;
        }
        vector<int> large;
        for (int i = 0; i < 160; i++) {
            int total = 0, n = 0;
            for (int r = std::max(i / 10 - 2, 0); r <= std::min(i / 10 + 2, 15); r++)
                for (int c = std::max(i % 10 - 2, 0); c <= std::min(i % 10 + 2, 9); c++)
                    if (r * 10 + c != i) {
                        total += board[r * 10 + c];
                        n++;
                    }
            mobility[i] /= std::pow(double(total) / n, 4);
            if (board[i] > 5) large.push_back(i);
        }
        std::stable_sort(large.begin(), large.end(),
                         [&](int a, int b) { return mobility[a] < mobility[b]; });
        // Reserve about half the affordable leftovers. Also try leaving
        // up to four hard digits in columns with at least 12 large digits.
        constexpr int skip = (161 - goal) / 2;
        constexpr int block = 3;
        Cells frozen{};
        for (int i = 0; i < skip && i < int(large.size()); i++) frozen.add(large[i]);
        {
            const auto own = index(groups);
            int high[10]{};
            for (int i : large) ++high[i % 10];
            vector<int> top;
            for (int i : large)
                if (!frozen.has(i) && high[i % 10] >= 12) top.push_back(i);
            std::sort(top.begin(), top.end(), [&](int a, int b) {
                return own[a].size() < own[b].size() || (own[a].size() == own[b].size() && a < b);
            });
            for (int i = 0; i < block && i < int(top.size()); i++) frozen.add(top[i]);
            for (int j : top) {
                if (frozen.has(j) || count[board[j]] <= count[10 - board[j]]) continue;
                bool easy = std::any_of(own[j].begin(), own[j].end(),
                                        [&](int k) { return !groups[k].need.any(); });
                if (!easy) {
                    frozen.add(j);
                    break;
                }
            }
        }
        groups.erase(std::remove_if(groups.begin(), groups.end(),
                                    [&](auto &g) { return g.rect.touches(frozen); }),
                     groups.end());
        for (auto &g : groups) g.need = g.rect - g.members;
        simplify(groups, 6, stop);
    }
};

// A group implies all cells in its rectangle will be removed. Each covered
// cell needs exactly one owner. Two groups cannot require each other first.
inline bool constrain(Solver &s, const vector<Group> &groups, const Grid &board,
                      Clock::time_point stop) {
    const auto own = index(groups);
    for (int j = 0; j < int(groups.size()); j++) {
        int x = 161 + j;
        auto m = groups[j].need | groups[j].members;
        while (m.any()) s.pair(-x, m.pop() + 1);
        if (!groups[j].need.any()) s.prefer(x);
    }
    vector<int> row;
    int possibleCount = 0;
    for (int i = 0; i < 160; i++) {
        int x = i + 1;
        if (own[i].empty()) {
            s.root(-x);
            continue;
        }
        possibleCount++;
        // This quick attempt tries to spend every accessible small digit
        // and match all accessible nines. The normal solver stays independent.
        if (board[i] <= 5 || board[i] == 9) s.root(x);
        row.clear();
        row.push_back(-x);
        for (int j : own[i]) {
            for (int k : own[i]) {
                if (k == j) break;
                s.pair(-161 - j, -161 - k);
            }
            row.push_back(161 + j);
        }
        s.add(row);
        if (!s.withinBounds() || (i % 16 == 0 && Clock::now() >= stop)) return false;
    }
    if (possibleCount < goal) return false;
    for (int j = 0; j < int(groups.size()); j++) {
        auto m = groups[j].need;
        while (m.any()) {
            int i = m.pop();
            row.clear();
            row.push_back(-161 - j);
            for (int k : own[i]) {
                if (groups[k].need.touches(groups[j].members)) {
                    if (k < j) s.pair(-161 - j, -161 - k);
                } else
                    row.push_back(161 + k);
            }
            // Add short support clauses for early propagation.
            if (row.size() <= 6 || 2 * (row.size() - 1) < own[i].size()) s.add(row);
        }
        if (!s.withinBounds() || (j % 128 == 0 && Clock::now() >= stop)) return false;
    }
    return true;
}

inline Route opening(const Grid &board, Clock::time_point stop) {
    if (std::find(board.begin(), board.end(), 0) != board.end() ||
        std::count_if(board.begin(), board.end(), [](uint8_t v) { return v <= 5; }) * 2 < goal)
        return {};
    Domain domain(board, stop);
    const auto &groups = domain.groups;
    if (groups.empty() || Clock::now() >= stop) return {};
    Solver solver(int(groups.size()), goal);
    if (!constrain(solver, groups, board, stop)) return {};
    while (solver.solve(stop)) {
        Route route{};
        auto grid = board;
        vector<int> selected;
        for (int i = 0; i < int(groups.size()); i++)
            if (solver.selected(161 + i)) selected.push_back(i);
        // A model may contain a longer cycle. Replay from the opening,
        // accepting only a legal sequence of the exact chosen groups.
        Cells cleared{};
        bool progress = true;
        while (progress) {
            progress = false;
            for (int &i : selected) {
                if (i < 0) continue;
                const auto &g = groups[i];
                if ((g.need - cleared).any()) continue;
                if (cleared.touches(g.members) || !possible(grid, g.move)) return {};
                route.take(grid, g.move);
                i = -1;
                progress = true;
                cleared = cleared | g.members;
            }
        }
        if (route.score >= goal) return route;
        vector<int> cut;
        for (int i : selected)
            if (i >= 0) cut.push_back(-161 - i);
        if (cut.empty()) break;
        solver.exclude(cut);
    }
    return {};
}
} // namespace ten::high
