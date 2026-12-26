#pragma once
// Supplementary features for estimating the remaining value of a rollout.
namespace tiles::mapped {
constexpr int E = 384;
struct Vista {
    Predictor start;
    Strategy move;

    Safety safety;
    void encode(const Public& p, float* features) {
        start.encode(p, features);
        List x(features + V);
        auto& f = start.f;
        const auto& h = p.tray;
        if (!p.active || p.known.count() > 120 || p.ready.count() > 57 || !f.n) {
            x.end(E - V);
            return;
        }
        int unknown = p.active - f.n - h.n;
        int gaps[4]{}, access[4]{}, force[4]{}, wild[4]{}, stock[4]{}, probes[4]{}, after[4]{};
        int settled[4]{}, pressure[4]{}, reveals[4]{}, branch[4]{}, vault[4]{}, lights[4]{};
        int count[4][K]{};
        float effort[4]{}, best[4]{};
        for (int i = 0; i < f.n; i++) {
            auto& a = f.c[i];
            const int d = std::min(a.len, 4);
            for (int t = d; t < 4; t++) {
                count[t][a.f]++;
                int n = f.grp[a.f].full;
                access[t]++;
                wild[t] += a.rotating;
                reveals[t] += a.newTop;
                effort[t] += a.press;
                best[t] = std::max(best[t], a.press);
                branch[t] += a.work > 0;
                vault[t] += a.blind;
                lights[t] += a.f == 17;
                if (a.top) {
                    probes[t] += a.newTop && n == 2;
                    after[t] += a.newTop && n >= 3;
                }
            }
        }
        int marked[K]{};
        (p.color & p.known).each([&](int k) { marked[p.face[k]]++; });
        int regular = 0, rotating = 0, minimal = 0, seen = 0, mixed = 0, tight = 0, mate = 0, safe = 0;

        for (int i = 1; i < K; i++) {
            int a = h.count[i], n = f.grp[i].known + a, unseen = f.grp[i].need;
            int z = p.used[i] + n;
            if (z) seen++;
            int base = z - p.colors[i] - marked[i];
            regular += base > 0;
            rotating += p.colors[i] + marked[i] > 0;
            minimal += unseen;
            mixed += base <= 0 && p.colors[i] > 0;
            tight += a > 0 && n < 3;
            if (f.grp[i].full == 2) mate += unseen;
            if (a == 2) safe += unseen;
            for (int t = 0; t < 4; t++) {
                int m = count[t][i] + a;
                gaps[t] += a > 0 && m == 2;
                force[t] += a > 0 && m == 1;
                stock[t] += m % 3 == 2;
                settled[t] += a * (m >= 3);
                pressure[t] += m >= 3 && a + 7 - h.n >= 3;
            }
        }
        const float free = std::max(0, unknown - minimal) * .066667f;
        for (int t = 0; t < 4; t++) {
            x(access[t] * .05f);
            x(branch[t] * .1f);
            x(wild[t] * .3f);
            x(vault[t] * .3f);
            x(gaps[t] * .5f);
            x(force[t] * .5f);
            x(settled[t] * .3f);
            x(pressure[t] * .3f);
            x(stock[t] * .3f);
            x(lights[t] * .5f);
            x(best[t] * .05f);
            x(effort[t] * .01f);
            x((h.n - settled[t]) * (h.n - settled[t]) * .0625f);
        }
        x((mate + f.spare * free) / std::max(1, unknown));
        x((safe + f.pairs * free) / std::max(1, unknown));
        x((mate + f.spare * free) * reveals[0] / std::max(1, unknown));
        x(reveals[0] * .25f);
        x(after[0] * .5f);
        x(probes[0] * .5f);
        x(seen * .1f);
        x(regular * .1f);
        x(rotating * .2f);
        x(mixed);
        x(tight);
        x(p.early() && (p.collected >= 7));
        x(p.early() && p.expiry() <= 2);
        x(p.early() && p.expiry() == 1);
        x(h.count[17] && p.early());
        x(p.early() && h.count[17] == 2);
        x(p.early() ? p.collected : 0);
        x(p.early() && p.collected + f.clock >= 10);
        x(p.early() ? 10 - p.collected - f.clock : 0);
        x(p.early() ? (10 - p.collected) * 30.f / std::max(15, p.active) : 0);
        x(p.items.revive + p.items.move + .5f * p.items.shuffle + .25f * p.items.undo);
        x(f.just && p.items.revive);
        x(f.just && p.items.shuffle);
        x(f.just && p.items.move);
        x(unknown == minimal);
        x((unknown - minimal) * .015f);
        auto opt = base(p);
        opt.transfer = false;
        opt.width = 7;
        opt.steps = 10;
        auto& d = move.d;
        if (!d.prepare(p, opt)) {
            x.end(E - V);
            return;
        }
        int route = 0, routeFresh = 0, routeTop = 0, routePay = 0, routeLoose = 0;
        if (h.n >= 4) {
            safety.route(p, d);
            route = safety.certain;
            for (int i = 0; i < d.r; i++)
                if (safety.routes[i]) {
                    const auto& a = f.c[f.ix[d.t[i].site]];
                    routeFresh += a.reveal;
                    routeTop += a.newTop;
                    routePay += a.work > 4;
                    routeLoose += a.leaf;
                }
        }
        x(route * .2f);
        x(h.n >= 4 && route == 0);
        x(h.n == 5 && route == 0);
        x(route == 1);
        x(routeFresh);
        x(routeTop);
        x(routePay);
        x(routeLoose);
        auto& b = move.pick;
        move.b.search<true>(d, p, opt, b);
        x(b.chosen < 0);
        x(b.layers * .1f);
        x(b.layers <= 3);
        x(b.clears * .33f);
        x(b.clears == 0);
        int choice = -1;
        for (int j = 0; j < d.r; j++)
            if (b.path[j].len > 0 && (choice < 0 || b.best[j] > b.best[choice])) choice = j;
        if (choice < 0) {
            x.end(E - V);
            return;
        }
        auto clip = [](float a) { return std::clamp(a * .015f, -3.f, 4.f); };
        x(clip(b.score));
        for (auto a : b.ceil) x(clip(a));
        for (auto a : b.ceil) x(clip(b.score - a));
        const auto& plan = b.path[choice];
        int flex = 0, pay = 0, end = 0, picks = 0;
        for (int j = 0; j < d.r; j++) {
            if (b.path[j].len == 0) continue;
            picks++;
            flex += b.best[j] > b.score - 10;
            pay += b.path[j].cost <= 2;
            end += b.path[j].cost >= 5;
        }
        x(flex * .2f);
        x(pay * .2f);
        x(end * .2f);
        x(picks * .1f);
        x(plan.load * .2f);
        x(plan.cost * .2f);
        x(plan.secure);
        x(plan.hold);
        x(plan.unsupported);
        x(plan.solo * .33f);
        x(plan.duo * .33f);
        x(plan.top * .1f);
        x(plan.cost >= 4);
        x(plan.cost >= 5);
        x(plan.cost >= 6);
        x(plan.load - plan.cost);
        x(plan.cost * plan.cost * .04f);
        int moved[K]{}, removed = 0, leaves = 0, blind = 0, color = 0, pile = 0, deep = 0, trapped = 0,
                        upper = 0;
        Mask remain = p.live;
        plan.got.each([&](int j) {
            const auto& t = d.t[j];
            moved[t.f]++;
            leaves += t.leaf;
            if (t.stored) {
                pile++;
                return;
            }
            auto& a = f.c[f.ix[t.site]];
            remain.clear(t.site);
            removed++;
            blind += a.blind;
            color += a.rotating;
            deep += a.work >= 8;
            upper += a.top;
            trapped += p.tray.count[t.f] && f.grp[t.f].full < 3;
        });
        int newTop = 0, newFace = 0, all = 0, highest = 0, opened = 0, progress = 0;
        int available[K]{};
        remain.each([&](int i) {
            auto& a = p.g->slot[i];
            auto wait = a.blockers & remain;
            highest = std::max(highest, (a.ancestors & remain).count());
            if (!wait.any()) {
                all++;
                if (!p.known.test(i))
                    newTop++;
                else
                    available[p.face[i]]++;
            }
            if (!p.known.test(i) && p.g->visible(a, remain)) newFace++;
            opened += wait.count() == 1;
        });
        int bottom = 0, support = 0, match = 0, needs = 0, both = 0, expected = 0;
        for (int i = 1; i < K; i++) {
            int load = (h.count[i] + moved[i]) % 3;
            bottom += h.count[i] && load == 0;
            support += load && available[i];
            match += load + available[i] >= 3;
            needs += load > 0 && available[i] + load <= 1;
            both += load == 2;
            if (load + available[i] == 2) expected += f.grp[i].need;
            progress += (h.count[i] + moved[i]) / 3;
        }
        x(removed * .1f);
        x(leaves * .33f);
        x(blind * .33f);
        x(color * .5f);
        x(pile * .5f);
        x(deep * .33f);
        x(trapped);
        x(upper * .2f);
        x(newTop);
        x(newFace * .5f);
        x(newTop == 0);
        x(newFace == 0);
        x(all * .1f);
        x(highest * .02f);
        x((f.peak - highest) * .25f);
        x(opened * .1f);
        x(bottom);
        x(support);
        x(match);
        x(needs);
        x(both);
        x(expected * 1.f / std::max(1, unknown));
        x(progress * .25f);
        x(newTop * 1.f / (1 + plan.cost));
        x(plan.cost * 1.f / (newFace + 1));
        x(plan.cost >= 4 && !newTop);
        x(plan.cost >= 5 && !newTop);
        x(plan.load == 6 && !match);
        x.end(E - V);
    }
};
} // namespace tiles::mapped
