#pragma once
#include "interlocked.hpp"

namespace tiles::mapped::alternatives {
// Split the overlap graph into connected components after trimming
// the shared cover at the top of the piles and the last
// few layers. A shared blocker contributes to each pile in proportion to
// the number of interior slots behind it.
struct Piles {
    static constexpr int capacity = 8;
    int core[S]{}, size[capacity]{}, nGroups = 0;
    float rel[S][capacity]{};
    void analyze(const Layout& g) {
        int depth[S]{};
        Mask open{}, group[capacity]{};
        for (int i = 0; i < g.n; ++i) {
            const auto& s = g.slot[i];
            s.parents.each([&](int j) { depth[i] = std::max(depth[i], 1 + depth[j]); });
            if (depth[i] >= 5 && s.height >= 4 && !s.blind) open.set(i);
        }
        for (int i = 0; i < g.n && nGroups < capacity; ++i) {
            if (!open.test(i)) continue;
            Mask members{};
            int queue[S], begin = 0, end = 0;
            auto visit = [&](int j) {
                if (!open.test(j)) return;
                open.clear(j);
                members.set(j);
                queue[end++] = j;
            };
            visit(i);
            while (begin < end) {
                const auto& s = g.slot[queue[begin++]];
                s.children.each(visit);
                s.parents.each(visit);
            }
            if (end < 8) continue;
            int k = nGroups++;
            group[k] = members;
            size[k] = end;
            members.each([&](int j) { core[j] = k + 1; });
        }
        for (int i = 0; i < g.n; ++i) {
            Mask reach = g.slot[i].below;
            reach.set(i);
            int total = 0;
            for (int j = 0; j < nGroups; ++j) {
                const int shared = (reach & group[j]).count();
                rel[i][j] = static_cast<float>(shared);
                total += shared;
            }
            if (total)
                for (int j = 0; j < nGroups; ++j) rel[i][j] /= total;
        }
    }
};

// A mask bit is one actual occurrence, including stored tiles. The first
// r occurrences can be played now. Unknown faces never supply a match.
// Sizes and order below are also the input contract of tray_model.hpp.
constexpr int options = 24, kinds = 16, G = 128, F = 40, C = 48;
struct Features {
    float state[G], symbol[kinds][F], action[options][C];
};
template <int N> struct Sink {
    float* x;
    int n = 0;
    void add(float t) {
        assert(n < N && std::isfinite(t));
        x[n++] = t;
    }
    void flag(int a, int size) {
        for (int i = 0; i < size; i++) add(i == a);
    }
    void cut(float value) { add(std::clamp(value, -1.f, 1.f)); }
};
inline u64 bit(int j) {
    return u64(1) << j;
}
template <class L> inline void loop(u64 m, L f) {
    for (; m; m &= m - 1) f(firstBit(m));
}

struct Way {
    u64 path;
    int face, length;
    float work;
};
struct Routes {
    struct Card {
        int i, f, dist, work, open, newly, hidden, corner, near, branch, adj, second;
        bool deep, blind, flat, storage;
        float force, pivot, peak, progress, flex;
        u64 path, release;
        int direct, maybe, done, best, other;
        float value;
    } cards[64];
    int ix[R], n, r, ct, count, pairs, load, room, rest;
    int free[K], tot[K], left[K], need[K], reserve[K], clear[K];
    u64 by[K];
    float force[S], cost[S], importance[S];
    Way route[256];
    bool counted = false;
    int idx(int a) const {
        if (a == MOVE) return options;
        if (a == UNDO) return options + 1;
        if (a == SHUFFLE) return options + 2;
        if (a < 0 || a >= R) return -1;
        return ix[a] >= 0 && ix[a] < r ? ix[a] : -1;
    }
    int action(int j) const {
        return j < r              ? cards[j].i
               : j == options     ? MOVE
               : j == options + 1 ? UNDO
               : j == options + 2 ? SHUFFLE
                                  : STOP;
    }
    // A triple needs all its known blockers. The union counts shared
    // blockers just once. Keep shortest lengths for *every* symbol even
    // if the bounded list for second-clear features fills up.
    void routes(int f, int size, u64 pool, u64 mask) {
        if (!size) {
            int len = pop(mask);
            if (len > room + 3) return;
            if (len < need[f]) need[f] = len;
            if (len <= room) clear[f]++;
            float value = 0;
            loop(mask, [&](int j) { value += cards[j].force; });
            if (count < 256) route[count++] = {mask, f, len, value};
            return;
        }
        while (pool) {
            int j = firstBit(pool);
            pool &= pool - 1;
            if (cards[j].path && pop(mask | cards[j].path) <= room + 3)
                routes(f, size - 1, pool, mask | cards[j].path);
        }
    }
    bool encode(const Public& p, const Piles& sh, Features& out, bool byQuota = false) {
        if (!p.active || p.tray.n >= 7 || p.mode != Ordinary) return false;
        // Face 17 is reserved for lightning. An inconsistent observation
        // cannot be used as an index into the ordinary symbol embeddings.
        if (p.tray.count[17] || p.used[17]) return false;
        for (auto f : p.face)
            if (f > kinds) return false;
        const auto& g = *p.g;
        int buried = p.reserve[0] + p.reserve[1] + p.reserve[2];
        if (p.known.count() + buried > 62 ||
            p.ready.count() + int(!!p.reserve[0]) + int(!!p.reserve[1]) + int(!!p.reserve[2]) > options)
            return false;
        n = r = count = ct = pairs = rest = 0;

        load = p.tray.n;
        room = 7 - load;
        std::fill(ix, ix + R, -1);
        std::fill(force, force + g.n, 1);
        std::fill(cost, cost + g.n, 0);
        std::fill(importance, importance + g.n, 0);
        for (int f = 0; f < K; f++) {
            free[f] = reserve[f] = clear[f] = 0;
            need[f] = 17;
            by[f] = 0;
            tot[f] = p.tray.count[f];
            if (tot[f]) {
                ct++;
                pairs += tot[f] == 2;
            }
        }
        int deepest = 0, blind = 0, center = 0, leaves = 0, locks = 0, junctions = 0, unlocks = 0;
        int core[Piles::capacity]{}, peak[Piles::capacity]{}, surface[Piles::capacity]{};
        float density = 0, holes = 0;
        p.live.reverse([&](int i) {
            auto& t = g.slot[i];
            t.distribute(i, force, p.live);
            int h = t.covering(p.live);
            if (t.blind) {
                ++blind;
                return;
            }
            int k = sh.core[i] - 1;
            if (k >= 0 && k < Piles::capacity) {
                ++core[k];
                peak[k] = std::max(peak[k], t.height);
                surface[k] += !h;
            }
            if (t.work == 0) ++leaves;
            if (PileOpening::central(t)) ++center;
            deepest = std::max(deepest, t.height);
            locks += h >= 2;
            junctions += t.children.count() > 1;
            density += sqrtf(t.work);
            if (!h) return;
            int v = (t.ancestors & p.live).count();
            if (!p.known.test(i)) holes += 1.f / (v + .75f);
            if (v > 8) return;
            (t.ancestors & p.ready).each([&](int j) {
                importance[j] += 1.f / (.7f + v);
                if (!p.known.test(i)) cost[j] += 1.f / (v * v + .5f);
            });
        });
        float progress[Piles::capacity]{};
        int mincore = 300, maxcore = 0, groups = 0, least = 300, tall = 0, roots = 0;
        for (int k = 0; k < sh.nGroups; ++k)
            if (core[k]) {
                ++groups;
                mincore = std::min(mincore, core[k]);
                maxcore = std::max(maxcore, core[k]);
                least = std::min(least, sh.size[k]);
                tall += peak[k];
                roots += surface[k];
            }
        if (!groups) mincore = least = 0;
        for (int k = 0; k < sh.nGroups; ++k)
            if (core[k]) progress[k] = (core[k] - mincore) * .12f;
        auto append = [&](int i, bool ready) {
            int j = n++, f = p.face[i];
            auto& a = cards[j];
            a = {};
            a.i = i;
            a.f = f;
            a.best = a.other = 20;
            a.path = bit(j);
            a.dist = 1;
            ix[i] = j;
            tot[f]++;
            by[f] |= bit(j);
            if (ready) free[f]++;
            if (i >= S) {
                reserve[f]++;
                a.storage = true;
                if (ready && p.reserve[p.handColumn(i)] > 1) {
                    a.open = 1;
                    a.work = 1;
                } else if (!ready) {
                    a.path |= bit(ix[i + 1]);
                    a.dist = 2;
                }
                a.flat = a.work == 0;
                return;
            }
            auto& t = g.slot[i];
            a.blind = t.blind;
            a.work = t.work;
            a.flat = !a.work;
            a.deep = PileOpening::central(t);
            a.force = sqrtf(force[i]);
            a.peak = t.height;
            int k = sh.core[i];
            a.pivot = k ? float(core[k - 1]) : 0.f;
            for (int l = 0; l < sh.nGroups; l++) {
                a.progress += sh.rel[i][l] * progress[l];
                a.flex += sh.rel[i][l] * sh.rel[i][l];
            }
            if (ready) {
                auto exposure = PileOpening::exposes(p, i);
                a.newly = exposure.selectable;
                a.corner = exposure.corner;
                (t.children & p.live).each([&](int q) {
                    int other = g.slot[q].covering(p.live) - 1;
                    a.open += other == 0;
                    a.adj += other == 1;
                    a.branch += g.slot[q].children.count() > 1;
                    a.near += p.known.test(q);
                    a.hidden += !p.known.test(q);
                });
                if (a.open > 1) unlocks++;
            }
        };
        p.ready.each([&](int i) { append(i, true); });
        for (int i = 0; i < 3; i++)
            if (p.reserve[i]) append(p.top(i), true);
        if (!n) return false;
        r = n;
        p.known.each([&](int i) {
            if (!p.ready.test(i)) append(i, false);
        });
        for (int i = 0; i < 3; i++)
            if (p.reserve[i] > 1) append(p.top(i) - 1, false);
        for (int j = r; j < n; j++) {
            auto& a = cards[j];
            int i = a.i;
            if (!a.storage) {
                bool known = true;
                (g.slot[i].ancestors & p.live).each([&](int k) {
                    if (ix[k] < 0)
                        known = false;
                    else
                        a.path |= bit(ix[k]);
                });
                if (!known) a.path = 0;
                a.dist = known ? pop(a.path) : 16;
            }
            loop(a.path, [&](int k) {
                if (k != j) cards[k].release |= bit(j);
            });
        }
        // How much work and how many alternatives do the observed routes share?
        int loose = 0, sum = 0, at = 0, near = 0, alone = 0, almost = 0, deepReady = 0;
        u64 sure = 0, may = 0, necessary = ~u64(0), certain = 0;
        for (int f = 1; f <= kinds; f++) {
            left[f] = (3 - tot[f] % 3) % 3;
            rest += left[f];
            if (tot[f] >= 3) routes(f, 3 - p.tray.count[f], by[f], 0);
            if (free[f] + p.tray.count[f] >= 3) {
                loose++;
                sum += (free[f] + p.tray.count[f]) / 3;
            }
            at += clear[f] > 0;
            near += need[f] <= room + 1;
            alone += free[f] + p.tray.count[f] == 1;
            almost += free[f] + p.tray.count[f] == 2;
        }
        auto first = bit(r) - 1;
        int second = 0, multi = 0, best = 30;
        float maxForce = 0;
        for (int k = 0; k < count; k++) {
            auto t = route[k];
            may |= t.path;
            if (t.length <= room) {
                best = std::min(best, t.length);
                necessary &= t.path;
                sure |= t.path;
                maxForce = std::max(maxForce, t.work / t.length);
            }
            bool joins = false;
            for (int l = 0; l < count; l++) {
                auto s = route[l];
                if (l == k || s.face == t.face) continue;
                if ((t.length <= room || s.length <= room) && pop(t.path | s.path) <= room + 3) {
                    joins = true;
                    break;
                }
            }
            if (joins && t.length <= room) {
                ++second;
                certain |= t.path;
            }
            if (t.length <= room) ++multi;
            loop(first & t.path, [&](int j) {
                auto& a = cards[j];
                a.best = std::min(a.best, t.length);
                a.direct += t.length <= room;
                a.maybe += t.length <= room + 3;
                a.done += t.length <= room && (t.face == a.f);
                a.second += joins && t.length <= room;
                if (joins) a.other = std::min(a.other, t.length);
                a.value = std::max(a.value, (t.work + 1.f) / (1.f + t.length));
            });
        }
        if (!multi) necessary = 0;
        // Board context, including the first three tray entries that
        // would move into reserve together.
        Sink<G> x{out.state};
        x.add(p.active * .01f);
        x.add(float(p.active) / g.n);
        x.add(1.f * g.n / 270.f);
        x.add(p.items.move);
        x.add(p.items.undo);
        x.add(p.items.shuffle);
        x.add(p.items.revive);
        x.add(p.undo >= 0);
        x.add(p.lastUndo >= 0);
        x.add(p.undo >= 0 && p.tray.count[p.undoFace] == 1);
        x.flag(load, 7);
        x.flag(pairs, 4);
        x.add(ct * .2f);
        x.add(buried / 6.f);
        x.add((p.reserve[0] == 2) + (p.reserve[1] == 2) + (p.reserve[2] == 2));
        x.add(r * .08f);
        x.add(n * .04f);
        x.add((n - r) * .06f);
        x.add(rest * .025f);
        int unknown = p.active - load - n;
        x.add(unknown * .01f);
        x.add((unknown - rest) * .01f);
        x.add(deepest * .066f);
        x.add(blind * .06f);
        x.add(center * .012f);
        x.add(leaves * .1f);
        x.add(locks * .016f);
        x.add(junctions * .025f);
        x.add(holes * .15f);
        x.add(unlocks * .25f);
        x.add(groups * .25f);
        x.add(mincore * .03f);
        x.add(maxcore * .03f);
        x.add((maxcore - mincore) * .04f);
        x.add(least * .03f);
        x.add(tall * .025f);
        x.add(roots * .12f);
        x.add(density * .002f);
        x.add(loose * .4f);
        x.add(sum * .4f);
        x.add(at * .3f);
        x.add(near * .25f);
        x.add(alone * .15f);
        x.add(almost * .18f);
        x.flag(std::min(at, 4), 5);
        x.flag(std::min(loose, 3), 4);
        x.add(pop(sure & first) * .17f);
        x.add(pop(may & first) * .12f);
        x.add(pop(necessary) * .3f);
        x.add(pop(certain & first) * .15f);
        x.add(second > 0);
        x.add(second > 2);
        x.add(maxForce * .2f);
        x.add(multi * .125f);
        x.add(std::min(best, 9) * .125f);
        x.add(count * .1f);
        x.add(unknown ? rest / float(unknown) : 0);
        x.add(std::min(1.f, p.active / 60.f));
        x.add(std::max(0.f, (p.active - 100) * .01f));
        for (int j = 0; j < 6; j++) {
            int f = j < load ? p.tray.face[j] : 0;
            x.add(f && p.tray.count[f] == 2);
            x.add(f && p.tray.count[f] + free[f] >= 3);
            x.add(f && p.tray.count[f] + free[f] == 2);
            x.add(f && clear[f]);
            x.add(f && tot[f] >= 3);
        }
        // Symbol features use the same weights for each of the sixteen
        // local IDs. The mean deck size is an input to the learned prior.
        // The rollout sampler separately enforces the template quotas.
        BalancedEstimate counts;
        counted = byQuota && counts.fit(p, tot);
        int available = 0, later = 0, sparse = 0;
        for (int f = 1; f <= kinds; f++) {
            Sink<F> z{out.symbol[f - 1]};
            const int h = p.tray.count[f], visible = tot[f] - h, owned = free[f] + h;
            int pos = 0, shorter = 0, deeper = 0, flat = 0, blindCount = 0, narrow = 0, fast = 0;
            int nearest = 10, secondDist = 10, thirdDist = 10;
            float maxh = 0, faceForce = 0, value = 0;
            for (int j = 0; j < std::min(3, load); j++) pos += p.tray.face[j] == f;
            loop(by[f], [&](int j) {
                auto& a = cards[j];
                if (a.dist < nearest) {
                    thirdDist = secondDist;
                    secondDist = nearest;
                    nearest = a.dist;
                } else if (a.dist < secondDist) {
                    thirdDist = secondDist;
                    secondDist = a.dist;
                } else if (a.dist < thirdDist)
                    thirdDist = a.dist;
                flat += a.flat;
                if (j < r) {
                    faceForce = std::max(faceForce, a.force);
                    maxh = std::max(maxh, a.peak);
                    blindCount += a.blind;
                    deeper += a.deep;
                    shorter += a.open;
                    narrow += a.hidden;
                    fast += a.newly + a.corner;
                }
                value = std::max(value, a.value);
            });
            int used = p.used[f], minimum = (g.n / 45) * 3;
            float spare = counted ? counts.unseen[f] : std::max(0.f, g.n / 15.f - tot[f] - used);
            float chance = (unknown ? std::min(1.f, spare / unknown) : 0);
            available += owned > 0;
            later += visible > 0;
            sparse += bool(used) && !visible && !h;
            z.flag(h, 3);
            z.add(pos);
            z.add(f == p.undoFace && p.undo >= 0);
            z.flag(std::min(3, free[f]), 4);
            z.add(visible * .4f);
            z.add(tot[f] / 4.f);
            z.add(reserve[f] * .5f);
            z.add(used / 18.f);
            z.add(left[f] * .5f);
            z.add(spare * .1f);
            z.add(chance * 10);
            z.add(counted ? counts.extra[f] : float(used + tot[f] > minimum));
            z.add(owned >= 3);
            z.add(owned == 2);
            z.add(tot[f] >= 3);
            z.add(need[f] <= room);
            z.add(need[f] <= room + 1);
            z.add(need[f] <= room + 3);
            z.add(need[f] / 12.f);
            z.add(nearest * .14f);
            z.add(secondDist * .14f);
            z.add(thirdDist * .14f);
            z.add(flat * .5f);
            z.add(deeper * .5f);
            z.add(blindCount);
            z.add(shorter * .4f);
            z.add(fast * .5f);
            z.add(narrow * .5f);
            z.add(faceForce / 5.f);
            z.add(maxh / 16.f);
            z.add(value / 5.f);
            z.add(tot[f] % 3 == 0);
            z.add(used > 0);
            z.add(free[f] && h);
            z.add(!visible && h);
            assert(z.n == F);
        }
        x.add(available / 10.f);
        x.add(later / 15.f);
        x.add(sparse / 6.f);
        // Per-action features distinguish a tile used for a clear from
        // a blocker that would release the same route.
        float high = 0;
        int gaining = 0, single = 0, fresh = 0;
        for (int j = 0; j < r; ++j) {
            auto& a = cards[j];
            int i = a.i, f = a.f;
            Sink<C> z{out.action[j]};
            const auto& t = g.slot[a.storage ? 0 : i];
            z.add(f);
            z.add(a.flat);
            z.add(a.storage);
            z.add(a.blind);
            z.add(a.deep);
            z.add(i == p.lastUndo);
            z.add(a.force * .2f);
            z.add(a.peak * .055f);
            z.add(sqrtf(a.work) * .13f);
            z.add(a.pivot * .04f);
            z.cut(a.progress);
            z.add(a.flex);
            z.add(a.open * .5f);
            z.add(a.adj * .5f);
            z.add(a.near * .4f);
            z.add(a.branch * .4f);
            z.add(a.hidden * .4f);
            z.add(a.newly * .5f);
            z.add(a.corner * .5f);
            z.add(pop(a.release) * .25f);
            z.add((!a.storage ? importance[i] : 0) * .5f);
            z.add(!a.storage ? cost[i] : 0);
            z.add(!a.storage ? t.span * .01f : 0);
            z.add(!a.storage ? t.depth * .06f : 0);
            z.add(!a.storage && sh.core[i]);
            z.add(a.work > 0 && a.work <= 3);
            z.add(a.work > 0 && !a.open && !a.newly && !a.corner);
            z.add(a.direct > 0);
            z.add(a.maybe > 0);
            z.add(a.done > 0);
            z.add(a.second > 0);
            z.add(bool(necessary & bit(j)));
            z.add(a.direct * .25f);
            z.add(a.maybe * .125f);
            z.add(a.done * .25f);
            z.add(a.second * .2f);
            z.add(a.best / 12.f);
            z.add(a.other / 12.f);
            z.add(a.value * .17f);
            int now = 0, extra = 0, assist = 0, straight = 0, behind = 0;
            loop(a.release, [&](int k) {
                auto& b = cards[k];
                auto same = b.f == f;
                if (b.dist == 2) {
                    ++now;
                    int h = p.tray.count[b.f] + same;
                    extra += h == 2;
                    assist += h == 1;
                    straight += same;
                }
                behind += b.deep;
            });
            z.add(now * .4f);
            z.add(extra);
            z.add(assist);
            z.add(straight);
            z.add(behind * .4f);
            z.add(p.tray.count[f] == 2);
            z.add((a.open + a.newly) > 0 && p.tray.count[f] == 2);
            z.add(free[f] + p.tray.count[f] == 3);
            z.add(tot[f] >= 4);
            assert(z.n == C);
            high = std::max(high, a.force);
            single += a.flat;
            gaining += !a.flat;
            fresh += a.newly + a.corner;
            deepReady += a.deep;
        }
        x.add(high * .18f);
        x.add(single * .2f);
        x.add(gaining * .1f);
        x.add(fresh * .17f);
        x.add(deepReady * .12f);
        x.add(center * .01f / (deepReady + 1));
        x.add(1.f / (loose + 1));
        x.add(1.f / (at + 1));
        x.add(sum == 0 && pairs == 0);
        x.add(sum == 0 && load >= 5);
        x.add(r == 1);
        x.add(n == r);
        x.add(p.active <= 42);
        x.add(p.active <= 84);
        assert(x.n <= G);
        return true;
    }
};
} // namespace tiles::mapped::alternatives
