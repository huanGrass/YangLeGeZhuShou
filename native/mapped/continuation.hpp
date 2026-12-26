#pragma once
#include "beam.hpp"
namespace tiles::mapped {
// Confirm exits from a tight tray before pruning choices. If no route
// exists, compare the number of reveals that could supply a missing copy.
struct Safety {

    int certain, routes[64], root[64];
    float rank[64], best;
    int probe;
    void route(const Public& s, const Desk& g) {
        const auto* p = &s;
        int hand = p->tray.n;
        certain = 0;
        for (int j = 0; j < g.r; j++) {
            routes[j] = root[j] = 0;
            const auto& t = g.t[j];
            if (t.site == p->lastUndo) continue;
            if (g.two & t.bit) {
                root[j] = routes[j] = 1;
                certain++;
                continue;
            }
            if (hand == 6) continue;
            Bits got{};
            got.add(j);
            auto tops = g.top;
            tops.erase(j);
            u32 pair = g.two | (t.bit & g.one);
            u32 single = (g.one & ~t.bit) | (t.bit & ~g.one);
            if ((g.solo & g.two) || ((g.one & t.bit) && g.free[t.f] >= 2)) {
                root[j] = routes[j] = 1;
                certain++;
                continue;
            }
            if (hand <= 4 && (g.duo & g.one || g.free[t.f] >= 3)) {
                root[j] = routes[j] = 1;
                certain++;
                continue;
            }
            t.release.each([&](int k) {
                auto& c = g.t[k];
                if (got.lacks(c.need)) return;
                if (c.bit & pair) routes[j] = 1;
                tops.add(k);
            });
            if (hand <= 4 && !routes[j]) {
                tops.each([&](int k) {
                    if (routes[j]) return;
                    auto& u = g.t[k];
                    Bits after = got;
                    after.add(k);
                    u32 need = pair | (u.bit & single);
                    if ((u.bit & single) && (g.free[u.f] > (k < g.r) + (u.f == t.f))) routes[j] = 1;
                    // both tops may have been exposed by the first pick
                    if (u.bit & single)
                        t.release.each([&](int i) {
                            if (i != k && g.t[i].bit == u.bit && tops.has(i)) routes[j] = 1;
                        });
                    u.release.each([&](int i) {
                        const auto& c = g.t[i];
                        if (need & c.bit && !after.lacks(c.need)) routes[j] = 1;
                    });
                });
            }
            certain += routes[j];
        }
    }
    void test(const Public& s, const Desk& g) {
        // Number of physically revealed faces on each possible route to the last slot.
        int n = g.r;
        int freq[K]{};
        int totalSeen = 0;
        for (int j = 0; j < n; j++) rank[j] = 0;
        for (int k = 1; k < K; k++) {
            freq[k] = (3 - (g.held[k] + g.total[k]) % 3) % 3;
            totalSeen += freq[k];
        }
        int hidden = s.active - s.tray.n - g.n;
        const float slack = std::max(0, hidden - totalSeen) / 15.f;
        float count[K];
        for (int f = 1; f < K; f++) count[f] = freq[f] + slack;
        int open[64]{}, joint[64][64]{};
        s.live.each([&](int i) {
            if (s.known.test(i)) return;
            auto a = s.g->slot[i].blockers & s.live;
            int x = a.count();
            if (x == 1) {
                a.each([&](int b) {
                    int j = g.ix[b];
                    if (j >= 0 && j < n) open[j]++;
                });
            } else if (x == 2 && s.tray.n == 4) {
                int start = -1;
                a.each([&](int b) {
                    int j = g.ix[b];
                    if (j >= 0 && j < n) {
                        if (start < 0)
                            start = j;
                        else {
                            joint[j][start]++;
                            joint[start][j]++;
                        }
                    }
                });
            }
        });
        float pairs = 0;
        for (int f = 1; f < K; f++)
            if (g.held[f] == 2) pairs += count[f];
        probe = -1;
        best = -1;
        for (int j = 0; j < n; j++) {
            auto& a = g.t[j];
            int f = a.f;
            if (a.site == s.lastUndo) continue;
            float outs = pairs + (g.held[f] == 1 ? count[f] : 0);
            float follow = 0, extra = 0;
            if (s.tray.n == 4) {
                for (int k = 0; k < n; k++) {
                    const auto& u = g.t[k];
                    int q = u.f;
                    if (k == j) continue;
                    int held = g.held[q] + (q == f);
                    float x = outs + (held == 1 ? count[q] : 0);
                    follow = std::max(follow, x * (open[k] + joint[j][k]));
                }
                for (int k = 1; k < K; k++)
                    if ((g.held[k] + (k == f)) == 1 && g.free[k] > (k == f)) extra += count[k];
            }
            float chance = (outs + extra) * open[j] + .825f * follow;

            rank[j] = chance + (a.gain * .02f);
            if (chance > 0 && (probe < 0 || rank[j] > best)) {
                probe = j;
                best = rank[j];
            }
        }
    }
};
struct Competent {
    Strategy core;
    Safety saf;
    int rapid(const Public& p) const {
        int best = -1;
        float work = -1;
        p.ready.each([&](int i) {
            int f = p.face[i];
            if (p.tray.count[f] != 2) return;
            float q = p.g->slot[i].root * (p.g->slot[i].blind ? 1.35f : 1.f);
            if (q > work) {
                work = q;
                best = i;
            }
        });
        for (int col = 0; col < 3; col++)
            if (p.reserve[col] && p.tray.count[p.face[p.top(col)]] == 2) {
                float q = p.reserve[col] == 2 ? 1.f : .1f;
                if (q > work) {
                    work = q;
                    best = p.top(col);
                }
            }
        return best;
    }
    int review(const Public& p, Options opt) {
        auto& b = core.b;
        auto& pick = core.pick;
        auto& d = core.d;
        const int load = p.tray.n;
        auto m = p.items;
        if (load == 7) return m.revive ? REVIVE : STOP;
        if (load == 6) {
            int a = rapid(p);
            if (a >= 0) return a;
            if (!m.revive) {
                if (m.move) return MOVE;
                if (m.undo && p.undo >= 0) return UNDO;
                if (m.shuffle && p.ready.any()) return SHUFFLE;
                return STOP;
            }
        }
        if (!d.prepare(p, opt)) return STOP;
        bool confirm = load >= 4 && !m.revive;

        if (confirm) {
            saf.route(p, d);
            if (load == 5 && !saf.certain) {
                if (m.move) return MOVE;
                if (m.shuffle && p.ready.any()) {
                    if (m.undo && p.undo >= 0 && p.tray.count[p.undoFace] == 1) return UNDO;
                    return SHUFFLE;
                }
                if (m.undo && p.undo >= 0) return UNDO;
                saf.test(p, d);
                return saf.probe >= 0 ? d.t[saf.probe].site : STOP;
            }
            if (load == 4 && !saf.certain && !m.move) {
                saf.test(p, d);
                if (m.shuffle && p.ready.any() && saf.probe < 0) return SHUFFLE;
                if (saf.probe >= 0) return d.t[saf.probe].site;
                if (!m.shuffle && !m.undo && saf.probe < 0) return STOP;
            }
            if (saf.certain == 1 && (!m.move || load == 5)) {
                for (int j = 0; j < d.r; j++)
                    if (saf.routes[j]) return d.t[j].site;
            }
        }
        b.search(d, p, opt, pick);
        int choice = pick.chosen;
        if (confirm && saf.certain && (load == 5 || (!m.shuffle && !m.move))) {
            if (choice < 0 || !saf.routes[choice]) {
                float best = -1e26f;
                for (int j = 0; j < d.r; j++)
                    if (saf.routes[j]) {
                        float val = pick.best[j];
                        if (val < -1e9f) val = d.t[j].gain - 1000;
                        if (val > best) {
                            best = val;
                            choice = j;
                        }
                    }
            }
            if (choice >= 0) return d.t[choice].site;
        }
        return fallback(d, p, opt, b, pick);
    }
};
} // namespace tiles::mapped
