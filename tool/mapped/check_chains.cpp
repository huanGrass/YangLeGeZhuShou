// Compare the compressed triple search with a step-by-step search on
// hypothetical continuations from complete templates. No external fixtures.
#include "../../native/mapped/chains.hpp"
#include <iostream>
#include <map>
#include <memory>
#include <stdexcept>

using namespace tiles::mapped;

namespace {
void check(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

// Generate legal clicks from the current view, without the compressed
// search's prerequisite masks or grouping. With no items or redraws, the
// remaining board and reserve heights identify a position in this draw.
using Memo = std::map<std::array<u64, W + 1>, int>;
int exhaustive(const World& world, int goal, int& budget, Memo& memo) {
    if (!goal) return 0;
    const Public& p = world.p;
    std::array<u64, W + 1> key;
    std::copy(p.live.x, p.live.x + W, key.begin());
    key[W] = p.reserve[0] + 3 * p.reserve[1] + 9 * p.reserve[2];
    if (auto it = memo.find(key); it != memo.end()) return it->second;
    if (--budget < 0) return -1;
    int best = 0;
    auto visit = [&](int i) {
        if (best < 0 || best == goal) return;
        const bool triple = p.tray.count[p.face[i]] == 2;
        if (p.tray.n == 6 && !triple) return;
        World next = world;
        check(next.step(i), "unplayable top");
        int result = exhaustive(next, goal - int(triple), budget, memo);
        best = result < 0 ? -1 : std::max(best, result + int(triple));
    };
    p.ready.each(visit);
    for (int col = 0; col < 3; ++col)
        if (p.reserve[col]) visit(p.top(col));
    if (best >= 0) memo[key] = best;
    return best;
}

void layout(Layout& g, int size) {
    g.n = size;
    for (int i = 0; i < size; ++i) {
        auto& slot = g.slot[i];
        slot.x = (i % 5) * 8 + (i / 5 % 2) * 4;
        slot.y = 0;
        for (int j = 0; j < i; ++j)
            if (std::abs(slot.x - g.slot[j].x) < 8) slot.blockers.set(j);
    }
    g.init();
}

void checkColorPool(int groups) {
    auto g = std::make_unique<Layout>();
    layout(*g, 45 + 3 * groups);
    Public p{};
    p.g = g.get();
    p.mode = Color;
    p.active = g->n;
    for (int i = 0; i < g->n; ++i) p.live.set(i);
    // Slot 0 was picked and undone. Its face is frozen. Slot 1 is
    // still rotating, and a third symbol was visible before a redraw.
    for (int i = 1; i < 3 * groups; ++i) p.color.set(i);
    p.colors[1] = 1;
    p.shown = 1u << 3;
    p.known.set(0);
    p.known.set(1);
    p.face[0] = 1;
    p.face[1] = 2;
    Inventory law;
    check(law.fit(p, true) && law.mystery == groups - 3, "unknown rotating symbols");
    Stream stream{182509};
    Pattern pattern;
    Pool bag{}, roll{};
    check(law.draw(stream, bag, roll, pattern) && bag.n == 45 && roll.n == 3 * groups - 2,
          "incorrect pool split after undo");
    for (int f = 1; f <= groups; ++f) p.shown |= 1u << f;
    check(law.fit(p, false) && law.left == 45, "known rotating symbols");
    p.color.clear(1);
    check(!law.fit(p, true), "incomplete rotating triple");
}

Public position(const Layout& g, Stream& stream, int load, int depth) {
    Public p{};
    p.g = &g;
    p.active = g.n;
    p.undo = p.lastUndo = -1;
    for (int i = 0; i < load; ++i) {
        int f;
        do f = 1 + stream.idx(6);
        while (p.tray.count[f] == 2);
        check(!p.tray.push(f), "unexpected clear");
    }
    for (int col = 0; col < 3; ++col) {
        p.reserve[col] = u8(depth);
        for (int i = 0; i < depth; ++i) p.face[S + 2 * col + i] = u8(1 + stream.idx(6));
    }
    for (int i = 3 * depth + load; i < g.n; ++i) {
        p.live.set(i);
        if ((g.slot[i].blockers & p.live).any()) continue;
        p.ready.set(i);
        p.known.set(i);
        p.face[i] = u8(1 + stream.idx(6));
    }
    return p;
}
} // namespace

int main() {
    for (int groups : {7, 8}) checkColorPool(groups);
    Stream random{7749923};
    ChainSearch solver;
    int verified = 0, skipped = 0, reached = 0;
    for (int size : {36, 108}) {
        auto g = std::make_unique<Layout>();
        layout(*g, size);
        for (int j = 0; j < 400; ++j) {
            const Public p = position(*g, random, 3 + j % 3, j / 3 % 3);
            Inventory inventory;
            Pattern pattern;
            World w{};
            check(inventory.fit(p, true) && w.make(p, random, inventory, pattern), "draw failed");
            const int goal = 2 + j % 4;
            check(solver.build(w, goal), "invalid geometry");
            Memo memo;
            auto compare = [&](int id) {
                World next = w;
                check(next.step(id), "invalid first pick");
                const int cleared = (p.active - next.p.active) / 3;
                int budget = 20000;
                int exact = exhaustive(next, goal - cleared, budget, memo);
                int actual = solver.trial(id, 20000);
                if (exact < 0 || actual < 0) {
                    ++skipped;
                    return;
                }
                check(actual == exact + cleared, "incorrect number of clears");
                check(solver.trial(id, 20000) == actual, "cache changed the result");
                ++verified;
                reached += actual == goal;
            };
            p.ready.each(compare);
            for (int col = 0; col < 3; ++col)
                if (p.reserve[col]) compare(p.top(col));
            check(solver.trial(0, 500) == -1, "removed tile accepted");
        }
    }
    check(verified > 2000 && reached > 0 && reached < verified, "insufficient coverage");
    std::cout << verified << " verified, " << reached << " reached goal, " << skipped << " over budget\n";
}
