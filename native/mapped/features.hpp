#pragma once
#include "board.hpp"
namespace tiles::mapped {
constexpr int G = 96, A = 96, B = 64;
struct Groups {
    int free, leaf, marked, locked, soon, open, prox, known, nonleaf, stored;
    int full, need;

    float strength;
};
struct Node {
    int i, f, ttl;
    bool top, blind, leaf, rotating;
    int work, peak, span, len;
    float mass, press, share;
    u64 path;
    int open, newTop, reveal, soon, tied, units, bridge, progress, boost, quota, bridge2;

    float best, others, assist;
};
// Feature order matches the exported layers. Summaries are shared by
// the move ranker and the value estimate at the rollout horizon.
// Adjacent blocks share a buffer. Check a block's own limit before
// writing, including in builds without assertions. Zero-pad unused inputs.
template <int Capacity> struct FeatureWriter {
    float* data;
    int size = 0;
    void operator()(float value) {
        assert(size < Capacity);
        if (size < Capacity) data[size++] = value;
    }
    void finish() { std::fill(data + size, data + Capacity, 0.f); }
};
struct Frontier {
    Groups grp[K];
    Node c[128];
    int ix[R];
    int n, r, just, solvable, spare, leaf, blind, park, pressure, pairs, pending, spinning, clock, marks;
    int peak, longest, deep, totalwork, barriers;
    float bestPress;

    int dist[S], peakUnder[S];
    float mass[S];
    bool init(const Public& p) {
        const auto& g = *p.g;
        const auto& hand = p.tray;
        const int load = hand.n;

        n = r = just = solvable = spare = leaf = blind = park = pressure = pairs = pending = spinning =
            clock = marks = 0;
        peak = longest = deep = totalwork = barriers = 0;
        bestPress = 0;
        if (p.ready.count() > 59 || p.known.count() > 120) return false;
        std::fill(ix, ix + R, -1);
        std::fill(grp, grp + K, Groups{});
        std::fill(mass, mass + g.n, 1);
        p.live.reverse([&](int i) {
            const auto& s = g.slot[i];
            dist[i] = (s.ancestors & p.live).count();
            int high = dist[i];
            s.distribute(i, mass, p.live);
            (s.children & p.live).each([&](int j) { high = std::max(high, peakUnder[j]); });
            peakUnder[i] = high;
            peak = std::max(peak, dist[i]);
            longest = std::max(longest, s.height);
            deep += dist[i] >= 30;
            blind += s.blind;
            leaf += !s.work;
            totalwork += dist[i];
            barriers += dist[i] < 4;
        });
        auto append = [&](int i, bool visible) {
            if (p.face[i] <= 0 || p.face[i] >= K) return;
            auto& a = c[n];
            a = {};
            a.i = i;
            a.f = p.face[i];
            a.top = visible;
            a.len = visible ? 0 : 9;
            if (i < S) {
                const auto& s = g.slot[i];
                a.blind = s.blind;
                a.work = s.work;
                a.mass = sqrtf(mass[i] - 1);
                a.span = s.span;
                a.peak = peakUnder[i];
                a.rotating = p.color.test(i);
                a.ttl = p.tick[i];
                a.press = (a.mass + .2f * s.height + 2 * s.root) * (s.blind ? 1.5f : 1);
                if (s.work && p.paid()) {
                    a.work = (s.below & p.live).count();
                    a.press = (a.mass + .2f * s.height + 2 * sqrtf(a.work)) * (s.blind ? 1.5f : 1);
                }
            } else if (p.reserve[p.handColumn(i)] == 2 && (i - S) % 2 == 1) {
                a.work = 1;
                a.mass = 1;
                a.press = 2;
            }
            a.leaf = a.work == 0;
            auto& f = grp[a.f];
            f.known++;
            marks += a.rotating;
            if (visible) {
                f.free++;
                f.leaf += a.leaf;
                f.marked += a.rotating;
                f.nonleaf += !a.leaf;
                f.stored += i >= S;
                f.strength += a.press;
                spinning += a.rotating;
                clock += a.ttl > 0;

                bestPress = std::max(bestPress, a.press);
            }
            ix[i] = n++;
        };
        p.ready.each([&](int i) { append(i, true); });
        for (int col = 0; col < 3; col++)
            if (p.reserve[col]) {
                append(p.top(col), true);
                park += p.reserve[col];
            }
        r = n;
        if (r >= B) return false;
        p.known.each([&](int i) {
            if (!p.ready.test(i)) append(i, false);
        });
        for (int col = 0; col < 3; col++)
            if (p.reserve[col] == 2) append(p.top(col) - 1, false);
        for (int j = r; j < n; j++) {
            auto& t = c[j];
            int i = t.i;
            u64 blocked = 0;
            int cost = 0;
            if (i >= S) {
                int k = ix[i + 1];
                if (k >= 0) {
                    blocked = u64(1) << k;
                    cost = 1;
                }
            } else {
                auto needed = g.slot[i].ancestors & p.live;
                cost = needed.count();
                if (cost > 6 || (needed & p.known).count() != cost) continue;
                needed.each([&](int key) {
                    int k = ix[key];
                    if (k >= 0 && k < r) blocked |= u64(1) << k;
                });
            }
            if (!blocked || cost > 6) continue;
            t.path = blocked;
            t.len = cost;
            auto& f = grp[t.f];
            f.locked++;
            f.soon += cost <= 2;
            f.open += cost == 1;
            if (cost <= 4) f.prox++;
            for (u64 bits = blocked; bits; bits &= bits - 1) {
                auto& a = c[firstBit(bits)];
                if (cost == 1) {
                    a.open++;
                    a.units += t.f == a.f;
                    a.tied += hand.count[t.f] > 0;
                    a.quota += t.rotating;
                    a.progress += t.f == 17;
                    a.soon += t.press >= 8;
                    a.best = std::max(a.best, t.press);
                }
                if (cost <= 3) {
                    int stock = f.free + hand.count[t.f];
                    int good = stock % 3;
                    a.bridge += cost == 1 && good == 2;
                    a.bridge2 += cost == 2 && good == 2;
                    a.boost += cost == 1 && good == 1;
                    a.assist += float(good * good) / cost;
                    a.share += 1.f / cost;
                }
            }
        }
        for (int j = 0; j < r; j++) {
            auto& a = c[j];
            int i = a.i;
            if (i < S) {
                Mask live = p.live;
                live.clear(i);
                const auto& s = g.slot[i];
                const auto under = s.under & live;
                under.each([&](int k) {
                    if (p.known.test(k)) return;
                    auto& q = g.slot[k];
                    auto need = q.blockers & live;
                    if (!need.any()) {
                        a.newTop++;
                        a.reveal++;
                        return;
                    }
                    if ((need & p.known).any() && g.visible(q, live)) a.reveal++;
                });
                for (int k = 0; k < r; k++)
                    if (j != k && c[k].f == a.f) a.others = std::max(a.others, c[k].press);
            }
        }
        for (int i = 1; i < K; i++) {
            auto& f = grp[i];
            int held = hand.count[i];
            f.full = f.free + held;
            f.need = (3 - (f.known + held) % 3) % 3;

            solvable += f.full / 3;
            if (f.full >= 3 && load - held <= 4) just++;
            if (held && f.full < 3) pressure += held;
            if (held == 2) pairs++;
            if (f.full == 2) spare++;
            if (held && f.full == 2) pending++;
        }
        return true;
    }
    // Tray loads, readily accessible groups, support behind blockers,
    // depth distribution and inventory of rotating faces.
    void summary(const Public& p, float* out) const {
        FeatureWriter<G> x{out};
        const auto h = p.tray;
        int load = h.n;
        auto m = p.items;
        x(p.active / 150.f);
        x(sqrtf(p.active) / 8);
        x(p.active <= 108);
        x(p.active <= 48);
        x(load / 4.f);
        for (int i = 0; i < 7; i++) x(load == i);
        x(m.move);
        x(m.revive);
        x(m.undo);
        x(m.shuffle);
        x(m.undo && p.undo >= 0);
        x((m.move + m.revive + m.shuffle + m.undo) * .25f);
        x(p.lastUndo >= 0);
        x(park / 3.f);
        x(r / 16.f);
        x(n / 36.f);
        x((n - r) * .05f);
        x(leaf * .08f);
        x(blind * .1f);
        x(peak * .02f);
        x(sqrtf(peak) * .15f);
        x(longest * .1f);
        x((peak + 1.f) / (p.active + 1.f));
        x(deep * .01f);
        x(totalwork * .0003f);
        x(barriers * .025f);
        x(pressure * .3f);
        x(pressure == 0);
        x(pairs * .5f);
        x(pending * .5f);
        x(solvable * .4f);
        x(solvable > 0);
        x(just * .5f);
        x(just > 0);
        x(spare * .3f);
        x(bestPress * .05f);
        int d[3][4]{}, e[6]{};
        int possible = 0, duo = 0, bonus = 0, wait = 0, secure = 0, choices = 0;
        for (int f = 1; f < K; f++) {
            auto& v = grp[f];
            int a = h.count[f], b = v.free;
            d[a][std::min(b, 3)]++;
            e[0] += v.open;
            e[1] += v.soon;
            e[2] += v.locked;
            e[3] += v.leaf;
            e[4] += v.need;
            e[5] += v.nonleaf;
            possible += (v.known + a) / 3;
            duo += (v.open + b + a) / 3;
            bonus += (v.soon + b + a) / 3;
            wait += v.full >= 2;
            secure += a && v.full >= 3;
            choices += v.full && v.nonleaf;
        }
        for (auto& u : d)
            for (int v : u) x(v * .33f);
        for (int a : e) x(a * .07f);
        x(possible * .15f);
        x(duo * .25f);
        x(bonus * .2f);
        x(wait * .15f);
        x(secure * .5f);
        x(choices * .1f);
        x(p.mode == 1);
        x(p.mode == 2);
        x(p.paid());
        x(p.early());
        x(p.early() ? p.collected * .125f : 0);
        x(p.early() && p.needed() <= 2);
        x(p.early() && p.needed() == 1);
        x(h.count[17]);
        x(clock);
        x(grp[17].known * .33f);
        x(grp[17].open);
        x(spinning * .33f);
        x(marks * .2f);
        x(p.color.count() * .05f);
        x(h.n - pairs > 3);
        x((h.n - pairs) * .25f);
        int boost = 0, news = 0, extras = 0, reach = 0, at = 0, mt = 0;
        for (int j = 0; j < r; j++) {
            auto& a = c[j];
            news += a.newTop;
            extras += a.reveal;
            boost += a.bridge;
            reach += a.open;
            at += a.work >= 15;
            mt += a.work > 0 && a.work < 15;
        }
        x(boost * .5f);
        x(news * .1f);
        x(extras * .1f);
        x(reach * .08f);
        x(at * .1f);
        x(mt * .1f);
        int f = p.undo >= 0 ? p.undoFace : 0;
        x(f && h.count[f] == 1);
        x(f && h.count[f] == 2);
        x(f && grp[f].full >= 3);
        x(f && grp[f].full == 2);
        x(f && p.undo >= S);
        x(p.active - n - load < 4);
        x(std::max(0, p.active - n - load) * .01f);
        x(spare && pairs);
        x.finish();
    }

    // Features of one legal pick, its alternatives of the same kind,
    // what it exposes and whether its copies can be reached in time.
    void nodeFeatures(const Public& p, int j, float* out) const {
        FeatureWriter<A> x{out};
        const auto& a = c[j];
        const auto& v = grp[a.f];
        const int i = a.i, f = a.f;
        const auto& hand = p.tray;
        int h = hand.count[f], b = v.free, t = h + b;
        x(1);
        x(i >= S);
        x(a.leaf);
        x(a.blind);
        x(i == p.lastUndo);
        x(a.work * .015f);
        x(sqrtf(a.work) * .15f);
        x(a.mass * .25f);
        x(a.press * .05f);
        x(a.others * .05f);
        x((a.press - a.others) * .05f);
        x(a.press >= bestPress);
        x(a.press >= bestPress * .6f);
        x(a.peak * .02f);
        x(a.peak * 1.f / (peak + 1));
        x(a.peak >= peak);
        x(a.span * .01f);
        x(i < S ? p.g->slot[i].height * .1f : 0);
        x(a.span > 60);
        x(a.work > 5);
        x(a.work > 20);
        x(a.work > 50);
        x(a.newTop);
        x(a.reveal * .5f);
        x(a.open * .5f);
        x(a.open + a.newTop >= 1);
        x(a.reveal > 0);
        x(a.best * .05f);
        x(a.soon);
        x(a.units);
        x(a.tied);
        x(a.bridge);
        x(a.bridge2);
        x(a.boost);
        x(a.share * .25f);
        x(a.assist * .25f);
        x(h == 0);
        x(h == 1);
        x(h == 2);
        x(h);
        x(b == 1);
        x(b == 2);
        x(b >= 3);
        x(b * .5f);
        x(t >= 3);
        x(t == 3);
        x(t == 2);
        x(t == 1);
        x(t >= 4);
        x(t >= 5);
        x(t >= 3 && hand.n - h <= 4);
        x(t >= 3 && h >= 1);
        x(v.full % 3 == 2);
        x(v.known * .25f);
        x(v.open * .5f);
        x(v.soon * .33f);
        x(v.prox * .33f);
        x(v.locked * .33f);
        x(v.leaf);
        x(v.stored);
        x(v.strength * .025f);
        x(v.nonleaf == 0);
        x(v.nonleaf >= 2);
        x(v.open + t >= 3);
        x(v.soon + t >= 3);
        x(v.known + h >= 3);
        x(v.known + h >= 6);
        x(v.need);
        x(v.need == 1);
        x(v.need == 2);
        x((p.used[f] + h + v.known) * .08f);
        x(p.used[f] * .08f);
        x(a.rotating);
        x(v.marked);
        x(v.marked && t - v.marked < 3);
        x(a.quota);
        x(f == 17);
        x(a.ttl > 0);
        x(a.ttl == 1);
        x(a.ttl * .25f);
        x(a.progress);
        x(a.ttl > 0 && p.needed() == 1);
        x(p.undoFace == f && p.undo >= 0);
        int q = 0;
        for (int k = 0; k < std::min(3, hand.n); k++) q += hand.face[k] == f;
        x(q);
        x(q && q == h);
        x(a.open + a.newTop);
        x(a.reveal == 0 && a.open == 0);
        x(h > 0 && t < 3);
        x(t == 2 && a.newTop > 0);
        x(a.units && t >= 2);
        x(f != 17 && h == 0);
        x.finish();
    }
};
constexpr int V = 224;
struct Stats {
    int per[4], possible[4], tier[4], end[4], top[4], benefit[4], sure[4], active[4], burst[4], total[4];
    float level[4], first[4], clearing[4], potential[4], strong[4];
    int delta[4];
    float hard[4], tall[4], growth[4];
};
struct Predictor {
    Frontier f;
    void encode(const Public& p, float* buf) {
        if (!f.init(p)) {
            std::fill(buf, buf + V, 0);
            return;
        }
        f.summary(p, buf);
        FeatureWriter<V - G> x{buf + G};
        const auto& h = p.tray;
        int l = h.n;
        Stats u{};
        const auto& g = *p.g;
        int width[8]{}, radius[8]{};
        int min = 0, logical = 0, uncertain = 0, outs = 0;
        int potential = 0, held = 0, locked = 0, open = 0, gaps = 0;
        int stack = 0, high = 0;
        int maxfree = 0;
        float stride = 0, walk = 0, maxpay = 0;
        float nearest[4] = {}, known[4] = {};
        int b[4][K] = {};
        p.live.each([&](int i) {
            const auto& a = g.slot[i];
            int d = f.dist[i];
            int ix = std::min(7, d);
            width[ix]++;
            radius[ix] += p.known.test(i);
            high += f.peakUnder[i] >= f.peak * .8f;
            stack += !a.blind && a.work <= 10 && a.height >= 3;
            walk += d * d;
            int tier = d == 0 ? 0 : d < 3 ? 1 : d < 8 ? 2 : 3;
            u.hard[tier] += sqrtf(a.work);
            u.tall[tier] += a.height;
            u.growth[tier] += sqrtf(f.mass[i]);
        });
        for (int i = 0; i < f.n; i++) {
            auto& a = f.c[i];
            int t = a.len == 0 ? 0 : a.len <= 2 ? 1 : a.len <= 4 ? 2 : 3;
            int k = a.f;
            b[t][k]++;
            const auto& v = f.grp[k];
            u.tier[t]++;
            u.level[t] += a.press;
            u.first[t] += a.press * (v.full >= 3);
            u.clearing[t] += a.press * (v.known + h.count[k] >= 3);
            u.potential[t] += a.press * (h.count[k] > 0);
            u.strong[t] += a.press * (h.count[k] == 2);
            if (a.len <= 3) u.delta[t] += v.known + h.count[k] >= 3;
            if (!a.top) continue;
            int j = std::min(3, v.full);
            u.top[j]++;
            if (a.work > 0) u.active[j]++;
            if (a.blind) u.burst[j]++;
            if (a.press > f.bestPress * .7f) u.end[j]++;
            u.benefit[j] += a.reveal;
            if (a.newTop) u.sure[j]++;
            if (a.press > maxpay && v.full >= 3) maxpay = a.press;
            if (a.reveal > 0 && a.press > stride) stride = a.press;
            if (v.full == 2 && a.newTop) outs += a.newTop;
            if (h.count[k] == 2 && v.free > 0) potential++;
            if (a.reveal > 0 && a.newTop) maxfree = std::max(maxfree, a.newTop);
            if (a.open > 0 && v.full >= 3) open += a.open;
            if (a.reveal > 0 && v.full >= 3) gaps += a.reveal;
        }
        for (int k = 1; k < K; k++) {
            auto& v = f.grp[k];
            int a = h.count[k];
            min += v.need;
            logical += v.full && v.full < 3;
            uncertain += v.full == 2 && v.known + a == 2;
            held += a && v.need > 0;
            locked += a && v.known + a >= 3 && v.full < 3;
            int sum = a;
            for (int j = 0; j < 4; j++) {
                sum += b[j][k];
                nearest[j] += std::max(0, sum / 3);
                known[j] += sum >= 3;
                u.per[j] += sum % 3 == 2;
                u.possible[j] += sum % 3 == 1;
                u.total[j] += a && sum >= 3;
            }
        }
        for (int i = 0; i < 4; i++) {
            x(width[i] * .1f);
            x(width[4 + i] * .1f);
            x(radius[i] * .1f);
            x(radius[4 + i] * .1f);
            x(u.hard[i] * .01f);
            x(u.tall[i] * .01f);
            x(u.growth[i] * .025f);
            x(u.level[i] * .01f);
            x(u.first[i] * .01f);
            x(u.clearing[i] * .01f);
            x(u.potential[i] * .01f);
            x(u.strong[i] * .01f);
            x(u.delta[i] * .1f);
            x(u.top[i] * .2f);
            x(u.active[i] * .15f);
            x(u.burst[i] * .5f);
            x(u.end[i] * .33f);
            x(u.benefit[i] * .2f);
            x(u.sure[i] * .33f);
            x(nearest[i] * .2f);
            x(known[i] * .2f);
            x(u.per[i] * .2f);
            x(u.possible[i] * .2f);
            x(u.total[i] * .3f);
        }
        x(high * .01f);
        x(stack * .1f);
        x(walk * .00001f);
        x(maxpay * .05f);
        x(stride * .05f);
        x(min * .1f);
        x(held * .5f);
        x(locked * .5f);
        x(logical * .1f);
        x(uncertain * .2f);
        x(outs * .5f);
        x(potential * .3f);
        x(open * .2f);
        x(gaps * .2f);
        x(maxfree);
        int rem = p.active - l - f.n - min;
        x(rem * .012f);
        x(rem == 0);
        x(rem <= 6);
        x(l == 5 && outs > 0);
        x(f.just == 0 && l >= 4);
        x(f.just == 0 && l >= 5);
        int per = 0;
        for (int i = 0; i < 3; i++) {
            int t = 0;
            if (i < h.n) {
                int z = h.face[i];
                t = h.count[z] + f.grp[z].free;
            }
            x(t);
            per += t >= 3;
        }
        x(per);
        x(f.pressure * f.pressure * .09f);
        x(f.pressure >= 4);
        x((p.active - l - f.n) * 1.f / p.active);
        x(f.r * 1.f / p.active);
        x.finish();
    }
};
} // namespace tiles::mapped
