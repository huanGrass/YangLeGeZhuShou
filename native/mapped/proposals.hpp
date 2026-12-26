#pragma once
#include "continuation.hpp"
#include "sampling.hpp"
#include "features.hpp"
namespace tiles::mapped {
constexpr int CG = 128, CF = 288, CO = 12;
struct Proposals {
    Frontier front;
    Strategy planner;
    Safety safety;
    Inventory bag;
    Options plan;
    int proposal[64], count;
    float merit[64];
    Pick priors;
    int best, defaultAction;
    static float clip(float x) { return std::clamp(x, -5.f, 5.f); }
    static float val(float x) { return x <= -1e7f ? -4.f : clip(.016f * x); }
    // Keep the incumbent first. Compare only real, selectable alternatives
    // and retain the tray checks independently of the estimated values.
    bool options(const Public& p, int a, Options opt) {
        if (p.tray.n >= 7 || !p.ready.any() || p.active <= 9 || a < 0) return false;
        if (!front.init(p) || !bag.fit(p, false)) return false;
        auto& d = planner.d;
        if (!d.prepare(p, opt)) return false;
        const int l = p.tray.n;
        if (l >= 4) safety.route(p, d);
        if (l == 5 && safety.certain == 1 && !p.items.revive && !p.items.move) return false;
        if (l == 6 && front.just && p.tray.count[p.face[a]] < 2) return false;
        plan = opt;
        planner.b.search<true>(d, p, opt, priors);
        best = priors.chosen >= 0 ? d.t[priors.chosen].site : -1;
        int original = d.ix[a];
        if (original < 0 || original >= d.r) return false;
        defaultAction = a;
        count = 0;
        u32 leaves = 0;
        for (int j = 0; j < d.r; j++) {
            const auto& c = d.t[j];
            const int i = c.site, h = d.held[c.f];
            if (i == p.lastUndo) continue;
            if (i != a) {
                if (l >= 4 && safety.certain && !safety.routes[j] &&
                    ((!p.items.revive && !p.items.move) || l == 5))
                    continue;
                if (l == 5 && !safety.certain && !p.items.revive) continue;
                if (l == 6 && h != 2 && (front.just || !p.items.revive)) continue;
                if (c.leaf && !c.marked) {
                    if (!(h == 2 || (h == 1 && d.free[c.f] >= 2 && l < 6))) continue;
                    if (leaves & c.bit) continue;
                    leaves |= c.bit;
                }
            }
            if (priors.best[j] < -1e10f && i != a && l < 6) continue;
            proposal[count] = j;
            const Node& v = front.c[front.ix[i]];
            float q = priors.best[j];
            if (q < -1e10f) q = c.gain - 40;
            q += c.gain * .32f + v.newTop * 2 + v.reveal * .5f + (l >= 4 && safety.routes[j] ? 2 : 0);
            merit[count++] = i == a ? 1e7f : q;
        }
        if (count < 2) return false;
        const int end = std::min(10, count);
        for (int k = 0; k < end; k++) {
            int j = k;
            for (int i = k + 1; i < count; i++)
                if (merit[i] > merit[j]) j = i;
            std::swap(proposal[k], proposal[j]);
            std::swap(merit[k], merit[j]);
        }
        if (d.t[proposal[0]].site != a) return false;
        return true;
    }
    void state(const Public& p, float* out) {
        front.summary(p, out);
        List x(out + G);
        const auto& d = planner.d;
        x(val(priors.score));
        x(val(priors.ceil[0]));
        x(val(priors.ceil[1]));
        x(val(priors.ceil[2]));
        x(priors.layers * .1f);
        x(priors.clears * .2f);
        x(priors.chosen < 0);
        x(plan.transfer);
        x(count * .1f);
        x(p.tray.n >= 4 ? safety.certain * .2f : 0);
        x(best == defaultAction);
        x(bag.missing * .2f);
        x(bag.left * .01f);
        x(bag.uniform);
        x(bag.missing == 0);
        x(p.active <= 81);
        x(p.active <= 33);
        x(p.active <= 132);
        x(p.tray.n == 3 || p.tray.n == 4);
        x(p.tray.n == 5 && !front.just);
        x(p.items.shuffle && p.items.undo);
        x(p.undo >= 0 && p.tray.count[p.undoFace] == 1);
        x((d.n + p.tray.n) * 1.f / p.active);
        x.end(CG - G);
    }
    // A narrow search for each first pick avoids inheriting scores from
    // a branch pruned or merged in the initial, wider search.
    void describe(const Public& p, int j, float* out, int width) {
        auto& d = planner.d;
        const auto& a = d.t[j];
        const int i = a.site, f = a.f, l = p.tray.n;
        front.nodeFeatures(p, front.ix[i], out);
        List x(out + A);
        x(a.gain * .05f);
        x(i == best);
        x(i == defaultAction);
        x(l >= 4 && safety.routes[j]);
        x(l >= 4 && safety.root[j]);
        x(l >= 4 && safety.certain == 1 && safety.routes[j]);
        x((p.items.move || p.items.revive) && p.tray.count[f]);
        x(a.stored && a.leaf);
        x(!d.free[f]);
        x(a.marked && d.free[f] == 1);
        x(bag.base[f] * .2f);
        x(bag.base[f] == 0);
        x(bag.base[f] * 15.f / std::max(10, bag.left));
        x(p.colors[f]);
        x(p.used[f] == 0);
        int regular = p.used[f] + d.total[f] + d.held[f] - p.colors[f];
        (p.color & p.known).each([&](int k) { regular -= p.face[k] == f; });
        x(regular <= 0);
        x(regular <= 2);
        x(regular * .05f);
        x(p.mode == 1 && a.marked && regular == 0);
        int lag = 0, wide = 0;
        if (i < S) {
            const auto& s = p.g->slot[i];
            (s.children & p.live).each([&](int k) {
                const auto& t = p.g->slot[k];
                lag += t.covering(p.live) == 2;
                wide += t.work > 4;
            });
        }
        x(lag);
        x(wide);
        x(a.marked && d.held[f] == 1);
        x(a.marked && d.held[f] == 2);
        auto opt = plan;
        opt.forced = j;
        opt.width = width;
        planner.b.search<true>(d, p, opt, planner.pick);
        auto& b = planner.pick;
        auto& q = b.path[j];
        float score = b.best[j];
        float base = priors.best[j];
        auto estimated = [&](float v) {
            x(val(v));
            x(v < -1e8f);
            x(v >= 0);
        };
        auto diff = [&](float v) {
            x(clip(v * .07f));
            x(clip(.007f * v));
            x(v > 0);
            x(v > -1);
            x(v > -5);
            x(v > -20);
        };
        estimated(base);
        estimated(score);
        diff(score - priors.score);
        diff(base - priors.score);
        diff(score - base);
        x(q.len > 0);
        x(q.len == opt.steps);
        x(q.len * .1f);
        int paid = 0;
        if (q.len) {
            x(q.load * .25f);
            x(q.cost * .25f);
            x(q.cost == 0);
            x(q.cost > 4);
            x(q.load - q.cost);
            x(q.secure);
            x(q.hold);
            x(q.unsupported);
            x(q.solo * .25f);
            x(q.duo * .33f);
            x(q.park);
            x(q.park && !plan.transfer);
            x((q.len + l - q.load) / 3.f * .33f);
            x(q.top * .1f);
            int leaves = 0, deep = 0, stored = 0, marked = 0, blind = 0, news = 0, open = 0, top = 0,
                loose = 0, locked = 0;
            float work = 0, scale = 0, total = 0;
            auto live = p.live;
            q.got.each([&](int j) {
                const auto& z = d.t[j];
                int i = z.site;
                if (i < S) live.clear(i);
                const auto& v = front.c[front.ix[i]];
                leaves += z.leaf;
                stored += z.stored;
                marked += z.marked;
                blind += v.blind;
                deep += v.work > 15;
                work += z.gain;
                total += v.press;
                news += v.reveal;
                open += v.newTop;
                top += v.top;
                loose += v.work <= 3;
                locked += v.work > 3 && !v.top;
                scale += v.peak / (1.f + front.peak);
            });
            x(leaves * .33f);
            x(stored);
            x(marked * .5f);
            x(blind * .5f);
            x(deep * .33f);
            x(work * .01f);
            x(total * .01f);
            x(news * .25f);
            x(open * .33f);
            x(top * .16f);
            x(loose * .25f);
            x(locked * .25f);
            x(scale * .25f);
            int fresh = 0, easy = 0, dark = 0;
            live.each([&](int k) {
                if (p.known.test(k)) return;
                const auto& t = p.g->slot[k];
                auto waiting = t.blockers & live;
                if (!waiting.any()) {
                    fresh++;
                    return;
                }
                if (waiting.count() == 1) easy++;
                if (p.g->visible(t, live)) dark++;
            });
            x(fresh * .25f);
            x(easy * .13f);
            x(dark * .25f);
            x(fresh == 0);
            x(fresh <= 1);
            x(q.cost > 3 && fresh == 0);
            x(q.load == 6 && fresh == 0);
            x(q.cost / (fresh + 1.f));
            for (int f = 1; f < K; f++)
                if (d.held[f] >= 1 && d.held[f] + d.free[f] < 3) paid++;
            x(paid);
        } else
            for (int k = 0; k < 36; k++) x(0);
        x.end(104);
        List y(out + A + 104);
        for (int k = 0; k < 5; k++) {
            const auto& z = b.track[k];
            y(z[0] > -1e6f);
            y(val(z[0]));
            y(z[0] > -1e6f ? clip(.03f * (z[0] - score)) : -3);
            for (int j = 1; j < 12; j++) y(z[j] * .35f);
        }
        y.end(CF - A - 104);
    }
};
} // namespace tiles::mapped
