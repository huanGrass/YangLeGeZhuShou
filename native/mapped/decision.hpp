#pragma once
#include "chains.hpp"
#include "weights.hpp"
#include "clock_value.hpp"

namespace tiles::mapped {
// Fixed work limits make a decision reproducible. Late in a round the
// number of plausible unseen triples falls, so test one more move there.
struct Limits {
    int samples = 60, batch = 10, horizon = 15;
    int candidates = 7, rivals = 2, rolloutWidth = 9, rolloutDepth = 10;
    int confidence = 12;
    int expansionLimit = 1960;
    bool protectTimer = false;
    float minimum = -.0018f, margin = .009f;
    float early = 0, middle = 0;
    static Limits forPosition(const Public& p) {
        Limits v;
        if (p.active > 156) {
            v.samples = 40;
            v.horizon = 14;
            v.rolloutWidth = 8;
            v.rolloutDepth = 9;
            v.confidence = 9;
            v.margin = .012f;
            v.minimum = -.0008f;
        } else if (!p.early() && p.active <= 99) {
            v.samples = 70;
            v.horizon = 16;
            v.rolloutWidth = 8;
            v.confidence = 11;
            v.candidates = 8;
            v.rivals = 3;
            v.margin = .007f;
        }
        return v;
    }
    // Once both transfers have been used the effect of spending an item
    // lasts longer. Simulate through at least the next few clears.
    static Limits forItems(const Public& p, int suggested) {
        Limits v;
        v.rolloutWidth = 8;
        v.confidence = 0;
        v.batch = 12;
        v.early = .1f;
        v.horizon = 19;
        v.margin = .016f;
        if (p.items.move) return v;
        if (suggested == UNDO) {
            v.samples = 96;
            v.horizon = 22;
            v.margin = .011f;
            v.early = .08f;
            v.middle = .25f;
        } else if (suggested >= 0) {
            v.samples = 72;
            v.horizon = 20;
            v.margin = .042f;
            v.middle = .15f;
        } else {
            v.samples = 96;
            v.horizon = 21;
            v.margin = .027f;
            v.middle = .15f;
        }
        return v;
    }
};

// When a timer is active, a hypothetical continuation should try to
// collect it. Leave room to add distinct faces before the last bolt.
inline int schedule(const Public& p, int action) {
    int bolt = -1, ttl = 5;
    float effort = -1;
    p.ready.each([&](int i) {
        if (!p.tick[i]) return;
        float value = p.g->slot[i].root;
        if (p.tick[i] < ttl || (p.tick[i] == ttl && value > effort)) {
            bolt = i;
            ttl = p.tick[i];
            effort = value;
        }
    });
    if (bolt < 0) return action;
    const auto& h = p.tray;
    if (p.needed() == 1) {
        if (ttl <= 1 || h.n >= 6) return bolt;
        float best = -1;
        int fill = -1;
        p.ready.each([&](int i) {
            int f = p.face[i];
            if (f == 17 || h.count[f]) return;
            const auto& t = p.g->slot[i];
            float value = t.root + .1f * t.height;
            if (value > best) {
                best = value;
                fill = i;
            }
        });
        return fill < 0 ? bolt : fill;
    }
    if (h.count[17] == 2 && h.n >= 4) return bolt;
    if (ttl == 1 && (h.n <= 3 || h.count[17] == 2)) return bolt;
    return action;
}

struct Comparison {
    struct Side {
        World game;
        int move;
        u64 key = 0;
        bool done = false;
        float missedReward = 0;
        float result = 0;

        void finish() {
            done = true;
            result = game.p.active ? -.45f * game.p.active * .01f : 1;
            if (missedReward) {
                float end = game.p.active ? -.18f * game.p.active * .01f : 1.f;
                if (game.p.early()) end -= missedReward;
                result += end - result;
            }
        }
        void advance() {
            if (done) return;
            const Public& p = game.p;
            if (move == STOP || !game.step(move) ||
                (p.tray.n == 7 && (!p.items.revive || !game.step(REVIVE))) || !p.active) {
                finish();
                return;
            }
            key = quickHash(p);
        }
    };
    struct Entry {
        u64 key;
        int move;
    };
    // Shared only across continuations of the current decision. The
    // simulation's policy sees the same public information as a player.
    static constexpr int slots = 4096;
    Entry cache[slots];
    Competent player;
    // Once the root alternatives have been copied into entries, reuse
    // their scratch space to review the common first few turns.
    Proposals shortlist;
    Vista predictor;
    Limits limits;
    bool timedRoot = false;
    float missedReward = 0;
    int expanded, wideReviews, initialVisible, profile;
    Pattern pattern;

    static int visible(const Public& p) {
        return p.known.count() + p.reserve[0] + p.reserve[1] + p.reserve[2];
    }

    int refine(const Public& p, int move, const Options& opt) {
        if (move < 0 || p.tray.n >= 6 || p.active < 22 || p.lastUndo >= 0 ||
            !shortlist.options(p, move, opt))
            return move;
        const auto& rank = model::weights().rank;
        float context[CG], shared[RankModel::first], x[CF];
        shortlist.state(p, context);
        rank.prepare(context, shared);
        float best = .0065f, reference = 0;
        int choice = move;
        for (int k = 0; k < std::min(shortlist.count, 6); ++k) {
            const int j = shortlist.proposal[k];
            const float gap = shortlist.priors.score - shortlist.priors.best[j];
            if (k && gap >= 65) continue;
            shortlist.describe(p, j, x, 9);
            const float score = rank.score(shared, x);
            if (!k) {
                reference = score;
                continue;
            }
            const float gain = score - reference - .00015f * std::max(0.f, gap);
            if (gain > best) {
                best = gain;
                choice = shortlist.planner.d.t[j].site;
            }
        }
        return choice;
    }

    // Only a rollout can see this projection. Protected fixed positions
    // may inform a route but never become selectable without exposure.
    int projected(const Public& p, Options opt) {
        opt.style = Options::Style::Clock;
        opt.transfer = p.items.move || p.items.revive;
        Public copy = p;
        if (p.items.shuffle) {
            (p.g->supply.fixed & p.live).each([&](int i) {
                if (!p.known.test(i) && (p.g->slot[i].blockers & p.live).count() <= 6) {
                    copy.known.set(i);
                    copy.face[i] = 17;
                }
            });
        }
        const int action = player.review(copy, opt);
        const int ttl = p.expiry();
        if (ttl >= 5) return action;
        if (p.needed() == 1) {
            const int next = schedule(p, action);
            if (next < 0 || p.tray.n < 6 || p.items.revive || p.tray.count[p.face[next]] == 2)
                return next;
        }
        if (p.expired >= 4 || (p.needed() <= 3 && p.active <= 135)) {
            int bolt = -1;
            float rank = -1;
            p.ready.each([&](int i) {
                if (p.tick[i] == ttl && p.g->slot[i].root > rank) {
                    bolt = i;
                    rank = p.g->slot[i].root;
                }
            });
            if (bolt >= 0 && (p.tray.count[17] == 2 || (ttl <= 1 && p.tray.n <= 4))) return bolt;
        }
        return action;
    }

    void choose(Side& side, int step) {
        if (side.done) return;
        const Public& p = side.game.p;
        // Before new information appears, many draws visit the same
        // positions. Spend more there, then vary the tradeoff between
        // uncovering cards, leaving tray space and using a transfer.
        const bool common = step <= 4 && !side.game.world && visible(p) + step == initialVisible;
        const int style = common ? 0 : profile;
        const u64 key = side.key ^ (u64(style) * 0xd20415967a1d3b45ull);
        Entry& hit = cache[key & (slots - 1)];
        if (!hit.key || hit.key != key) {
            auto opt = base(p);
            opt.steps = std::min(limits.rolloutDepth, p.active);
            opt.width = p.tray.n >= 5 ? std::min(limits.rolloutWidth, 8) : limits.rolloutWidth;
            bool review = false;
            if (common && wideReviews < 10 && p.tray.n < 6) {
                opt.width = 27;
                opt.steps = std::min(14, p.active);
                review = wideReviews++ < 5;
                expanded += review ? 14 : 5;
            } else if (style == 1) {
                opt.width = std::max(6, opt.width - 2);
                opt.steps = std::min(opt.steps + 2, p.active);
                opt.debt = -.93f;
                opt.cover = -1.15f;
            } else if (style == 2) {
                opt.steps = std::min(p.active, std::max(7, opt.steps - 1));
                opt.cover = -.8f;
                opt.debt = -.64f;
                opt.transfer = !p.early() && (p.items.revive || p.items.move) && p.active < 147;
                opt.pay = -42;
            } else if (style == 3) {
                opt.width = std::min(13, opt.width + 3);
                opt.steps = std::min(opt.steps + 1, p.active);
                opt.transfer = false;
                opt.debt = -.89f;
            }
            hit.key = key;
            ++expanded;
            if (timedRoot && p.early()) {
                hit.move = projected(p, opt);
            } else {
                // Keep one general continuation in every four draws after
                // a simulated payout. Alternatives share the same profile.
                if (timedRoot && p.paid() && profile < 3) {
                    opt.style = Options::Style::Clock;
                    opt.transfer = p.items.move || p.items.revive;
                }
                hit.move = player.review(p, opt);
                if (review) hit.move = refine(p, hit.move, opt);
                if (p.early()) hit.move = schedule(p, hit.move);
            }
        }
        side.move = hit.move;
        if (side.move == STOP) side.finish();
    }
    struct Horizon {
        float score[32];
        uint32_t seen;
    };
    float value(const Side& s) {
        if (s.done) return s.result;
        float features[E];
        const auto& p = s.game.p;
        predictor.encode(p, features);
        if (timedRoot) {
            float all[timed::inputs], v[4];
            std::copy(features, features + E, all);
            timed::describe(p, all + E);
            timed::forecast().predict(all, v);
            const float value = v[0] - .18f * v[1] + missedReward * (v[2] - 1) + .02f * (v[3] - 1);
            // A payout that exhausts the bolt supply also removes a
            // possible stranded triple from both main piles.
            return p.paid() && p.used[17] >= p.g->supply.gold ? value + .018f : value;
        }
        float score = model::weights().outcome.evaluate(features);
        if (p.early()) {
            int active = 0;
            p.ready.each([&](int i) { active += p.tick[i] > 0; });
            score += .026f * (p.collected + .65f * std::min(active, p.needed()) - p.goal);
        }
        return score;
    }

    // Both lines start with the same assignments and shuffle stream.
    // If they rejoin, any intermediate difference also cancels. A fixed
    // horizon keeps recommendations independent of the processor speed.
    float paired(const World& world, int a, int b, Horizon& forecast) {
        Side old{world, a}, next{world, b};
        if (timedRoot) old.missedReward = next.missedReward = missedReward;
        float diff = 0, remaining = 1;
        for (int i = 1; i <= limits.horizon; i++) {
            old.advance();
            next.advance();
            if (!old.done && !next.done && old.key == next.key && old.game.world == next.game.world)
                return 0;
            if (old.done && next.done) return diff + remaining * (next.result - old.result);
            bool last = i == limits.horizon || (i >= 6 && (old.done || next.done));
            if (!last) {
                choose(old, i);
                choose(next, i);
            }
            float weight = last ? remaining : i == 6 ? limits.early : i == 15 ? limits.middle : 0;
            if (weight > 0) {
                // At an early termination no next move was selected.
                // Its reference value can differ from an intermediate
                // evaluation of the same step in a longer comparison.
                float reference;
                if (last && i < limits.horizon)
                    reference = value(old);
                else {
                    const u32 bit = 1u << i;
                    if (!(forecast.seen & bit)) {
                        forecast.score[i] = value(old);
                        forecast.seen |= bit;
                    }
                    reference = forecast.score[i];
                }
                diff += weight * (value(next) - reference);
                remaining -= weight;
                if (last) return diff;
            }
        }
        return diff;
    }

    struct Rival {
        int action;
        float expected, chain;
        double sum = 0, squares = 0;
        bool active = true;
    };
    // Up to four competing moves, or up to two item or probing choices.
    Rival entries[4];
    int count = 0;
    void add(int site, float gain, int max, float chain = 0) {
        assert(max >= 1 && max <= 4);
        int j = count;
        while (j && entries[j - 1].expected < gain) {
            if (j < max) entries[j] = entries[j - 1];
            j--;
        }
        if (j < max) entries[j] = Rival{site, gain, chain};
        count = std::min(count + 1, max);
    }
    int compare(const Public& p, int incumbent, Limits cfg, ReviewScores* report = nullptr) {
        if (!count) return incumbent;
        Inventory inventory;
        if (!inventory.fit(p, true)) return incumbent;
        timedRoot = timed::applies(p);
        missedReward = cfg.protectTimer ? .18f : .075f;
        if (timedRoot && !cfg.protectTimer) cfg.expansionLimit = 2200;
        limits = cfg;
        pattern.plain.n = pattern.color.n = 0;
        expanded = wideReviews = 0;
        initialVisible = p.mode != Lightning && incumbent >= 0 ? visible(p) : -1;
        Stream random{0x9e3779b97f4a7c15ull * 87991 +
                      0x3243f6a8885a308dull * u64(3 + p.tray.n + p.active)};
        std::fill(std::begin(cache), std::end(cache), Entry{});
        float top = cfg.margin;
        int action = incumbent;
        for (int i = 1; i <= cfg.samples; i++) {
            // The two sides and all rivals share a playing style per draw.
            profile = i % 4;
            World root{};
            if (!root.make(p, random, inventory, pattern)) {
                if (report) report->clear();
                return incumbent;
            }
            bool more = false;
            Horizon forecast{};
            for (int k = 0; k < count; k++) {
                auto& r = entries[k];
                if (!r.active) continue;
                const float v = paired(root, incumbent, r.action, forecast);
                r.sum += v;
                r.squares += v * v;
                if (i == cfg.samples || i % cfg.batch == 0) {
                    // Shrink small samples toward the quick rank. These
                    // cutoffs limit work and leave close calls to JS.
                    float estimate = float((r.sum + cfg.confidence * r.expected) / (i + cfg.confidence));
                    estimate += r.chain;
                    float error = std::sqrt(float(std::max(.05, r.squares - r.sum * r.sum / i))) / i;
                    if (i == cfg.samples || expanded >= cfg.expansionLimit || estimate - 1.95f * error > cfg.margin) {
                        // The comparator requires an improvement over the switching
                        // margin. Report net gains in points relative to staying put.
                        if (report) {
                            report->set(incumbent, 0);
                            report->set(r.action, 100 * (estimate - cfg.margin));
                        }
                        if (estimate > top) {
                            top = estimate;
                            action = r.action;
                        }
                        r.active = false;
                    } else if (estimate + 1.23f * error < cfg.margin * .56f || !r.squares) {
                        r.active = false;
                    }
                }
                more |= r.active;
            }
            if (!more) break;
        }
        return action;
    }
};

struct Solver {
    ChainSearch chains;
    Comparison check;

    // Between timers there is time to compare a transfer with a probe.
    // Leave deadlines and the final approach to the reward planner.
    static bool timedPressure(const Public& p) {
        return p.early() && p.goal == 12 && p.active >= 18 && p.active <= 204 &&
               p.collected >= 2 && p.needed() > 1 && p.tray.n >= 4 && p.tray.n <= 6 &&
               p.expiry() == 5;
    }

    static bool legalItem(const Public& p, int a, bool allowBeforeRevive = false) {
        return (allowBeforeRevive || !p.items.revive) && p.tray.n >= 4 && p.tray.n <= 6 &&
               ((a == MOVE && p.items.move) || (a == SHUFFLE && p.items.shuffle && p.ready.any()) ||
                (a == UNDO && p.items.undo && p.undo >= 0 && p.undoFace > 0 && p.tray.count[p.undoFace]));
    }

    // No guaranteed triple fits before a full tray. Check the option of
    // moving or returning tiles before using the last shuffle.
    int items(const Public& p, int original, ReviewScores* report = nullptr) {
        const auto& h = p.tray;
        if (p.active > 195 || p.items.revive || !p.items.shuffle || h.n < 4 || h.n >= 7) return original;
        if (original >= 0 && (h.n == 6 || h.count[p.face[original]] == 2)) return original;
        const bool transferred = !p.items.move;
        if ((original == UNDO && !transferred) || (original < 0 && !legalItem(p, original)))
            return original;
        auto& shortlist = check.shortlist;
        auto& d = shortlist.planner.d;
        if (!d.prepare(p, base(p))) return original;
        auto& s = shortlist.safety;
        s.route(p, d);
        if (s.certain) {
            // If the old policy prepared a shuffle by undoing, a newly
            // reachable clear may be a better use of the free slot.
            if (transferred && original == SHUFFLE && p.lastUndo >= 0) {
                int target = check.player.review(p, base(p));
                if (target >= 0 && target != p.lastUndo && d.ix[target] >= 0 && s.routes[d.ix[target]])
                    return target;
            }
            return original;
        }
        check.count = 0;
        if (original != SHUFFLE) check.add(SHUFFLE, 0, 2);
        if ((original == MOVE || (!transferred && original == SHUFFLE)) && legalItem(p, UNDO))
            check.add(UNDO, 0, 2);
        if ((original == SHUFFLE || original == UNDO) && h.n <= 5) {
            s.test(p, d);
            float highest = -1e10f;
            int pick = -1;
            for (int j = 0; j < d.r; j++) {
                const auto& t = d.t[j];
                if (t.site == original || t.site == p.lastUndo || (t.leaf && !d.held[t.f])) continue;
                if (h.n == 5 && s.rank[j] < .5f) continue;
                float priority = t.gain + 2.7f * s.rank[j] + 10 * (d.held[t.f] == 1);
                if (priority > highest) {
                    highest = priority;
                    pick = t.site;
                }
            }
            if (pick >= 0) check.add(pick, 0, 2);
        }
        // Only an item proposal can be replaced by a tile here. When a
        // tile survives an item check it still has its own review below.
        return check.compare(p, original, Limits::forItems(p, original), original < 0 ? report : nullptr);
    }

    // Items leave the visible countdown unchanged. When a move or undo
    // is legal it can buy room for a timer which would otherwise be lost.
    static bool reviewClock(const Public& p) {
        return timed::applies(p) && p.needed() > 1 && p.collected >= 2 &&
               p.expiry() <= 2 && p.expired >= 2;
    }

    int clocks(const Public& p, int incumbent, ReviewScores* report) {
        const int ttl = p.expiry(), load = p.tray.n;
        int bolt = -1, active = 0, fixed = 0;
        float work = -1;
        p.ready.each([&](int i) {
            if (p.tick[i]) ++active;
            if (p.tick[i] != ttl || i == p.lastUndo) return;
            const auto& s = p.g->slot[i];
            if (s.root > work) {
                work = s.root;
                bolt = i;
            }
        });
        if (bolt < 0) return incumbent;
        if (p.items.shuffle)
            (p.g->supply.fixed & p.live).each([&](int i) { fixed += !p.ready.test(i); });
        const int held = p.tray.count[17];
        const bool critical = p.expired >= 4 || (p.needed() <= 3 && active + fixed <= p.needed());
        const bool mayPick = held == 2 || load < 6 || p.items.revive;
        const bool earns = incumbent >= 0 && incumbent < S && p.tick[incumbent];
        if (ttl == 1 && critical && mayPick && (held == 2 || load <= 3) && !earns) return bolt;

        auto& menu = check.shortlist;
        auto& d = menu.planner.d;
        auto opt = base(p);
        opt.width = 28;
        opt.transfer = p.items.revive || p.items.move;
        if (!d.prepare(p, opt)) return incumbent;
        auto& safe = menu.safety;
        safe.route(p, d);
        if (earns && (held == 2 || (ttl == 1 && critical && load < 5))) return incumbent;
        check.count = 0;
        if (!earns && mayPick) check.add(bolt, .002f, 4);
        if (critical && load >= 4) {
            for (int a : {MOVE, UNDO, SHUFFLE}) {
                if (a == incumbent || !legalItem(p, a, true)) continue;
                if (a == SHUFFLE && load == 4) continue;
                if (check.count < 4) check.add(a, 0, 4);
            }
        }
        if (earns || incumbent < 0 || ttl == 2) {
            auto& pick = menu.planner.pick;
            menu.planner.b.search(d, p, opt, pick);
            int other = -1;
            float best = -1e20f;
            for (int j = 0; j < d.r; j++) {
                const auto& t = d.t[j];
                const int i = t.site;
                if (i == p.lastUndo || i == incumbent || t.f == 17 || t.leaf) continue;
                const int copies = d.held[t.f];
                if (load >= 6 && !p.items.revive && copies != 2) continue;
                if (load >= 4 && safe.certain && !safe.routes[j]) continue;
                if (load >= 5 && !p.items.revive && copies != 2 && !safe.routes[j]) continue;
                const float v = (pick.best[j] < -1e7f ? -60 : pick.best[j]) + t.gain * .42f + 4 * copies;
                if (v > best) {
                    other = i;
                    best = v;
                }
            }
            if (other >= 0 && check.count < 4) check.add(other, 0, 4);
        }
        if (!check.count) return incumbent;
        Limits cfg;
        cfg.horizon = 20;
        cfg.rolloutWidth = 8;
        cfg.samples = 84;
        cfg.margin = .008f;
        cfg.confidence = 0;
        cfg.batch = 12;
        cfg.early = .09f;
        cfg.middle = .13f;
        cfg.expansionLimit = 5600;
        cfg.protectTimer = true;
        return check.compare(p, incumbent, cfg, report);
    }

    int timedItems(const Public& p, int original, ReviewScores* report) {
        auto& d = check.shortlist.planner.d;
        if (!d.prepare(p, base(p))) return original;
        auto& safety = check.shortlist.safety;
        safety.route(p, d);
        if (safety.certain) return original;

        // Play each alternative on the same draws. The original continuation
        // already models a revival if it fills the seventh slot.
        check.count = 0;
        for (int a : {UNDO, MOVE, SHUFFLE})
            if (a != original && legalItem(p, a, true)) check.add(a, 0, 4);
        if (p.tray.n < 6) {
            safety.test(p, d);
            if (safety.probe >= 0 && d.t[safety.probe].site != original)
                check.add(d.t[safety.probe].site, 0, 4);
        }
        Limits cfg;
        cfg.rolloutWidth = 8;
        cfg.confidence = 0;
        cfg.samples = 36;
        cfg.batch = 9;
        cfg.horizon = 16;
        cfg.margin = .022f;
        cfg.early = .17f;
        return check.compare(p, original, cfg, original < 0 ? report : nullptr);
    }

    int decide(const Public& p, int incumbent, ReviewScores* report = nullptr) {
        if (p.active < 18 || p.active > 285 || (p.mode != Ordinary && p.active > 213) || p.tray.n >= 7)
            return incumbent;
        if (p.early()) {
            // Keep the existing final timer planner and the visible
            // last-bolt guard. Only compare earlier deadlines here.
            if (reviewClock(p)) return clocks(p, incumbent, report);
            if (p.active > 204 || p.collected < 2 || (p.expiry() <= 2 && !timed::applies(p)) ||
                (p.needed() == 1 && p.expiry() < 5))
                return incumbent;
            if (timedPressure(p)) {
                const int next = timedItems(p, incumbent, report);
                if (next != incumbent) return next;
            }
        } else {
            const int next = items(p, incumbent, report);
            if (next != incumbent) return next;
        }
        if (incumbent < 0) return incumbent;
        Limits cfg = Limits::forPosition(p);
        if (timed::applies(p)) {
            cfg.confidence = 9;
            cfg.minimum = -.006f;
            cfg.margin = .0085f;
            cfg.samples = 54;
            cfg.horizon = 15;
            cfg.batch = 9;
            cfg.rolloutWidth = 8;
            cfg.rolloutDepth = 10;
        }
        auto& shortlist = check.shortlist;
        if (!shortlist.options(p, incumbent, base(p))) return incumbent;
        const auto& rank = model::weights().rank;
        float context[CG], shared[RankModel::first], x[CF];
        shortlist.state(p, context);
        rank.prepare(context, shared);

        // Use the ranker only to allocate simulations. Compare each
        // candidate to a fresh search forced to play the original move.
        const auto& prior = shortlist.priors;
        if (!p.items.move && !p.items.revive && p.tray.n <= 5 && p.active <= ChainSearch::capacity)
            cfg.candidates = ChainSearch::maxPicks;
        const int end = std::min(cfg.candidates, shortlist.count);
        float chainsByPick[ChainSearch::maxPicks]{};
        if (chains.estimate(p, shortlist, end, chainsByPick)) {
            cfg.rivals = 4;
            cfg.minimum = -.013f;
            cfg.margin = .008f;
            cfg.batch = 12;
            cfg.samples = 84;
            cfg.horizon = 17;
        }
        check.count = 0;
        float reference = 0, start = 0;
        for (int k = 0; k < end; k++) {
            int j = shortlist.proposal[k];
            const float gap = prior.score - prior.best[j];
            if (k && gap > 128.f) continue;
            shortlist.describe(p, j, x, 12);
            const float score = shortlist.planner.pick.best[j];
            const float q = rank.score(shared, x);
            if (!k) {
                start = score;
                reference = q;
                continue;
            }
            const float correction =
                .000095f * std::clamp(score - start, -50.f, 30.f) - .000055f * std::clamp(gap, 0.f, 70.f);
            const float gain = (q - reference) + correction + .32f * chainsByPick[k];
            if (gain > cfg.minimum)
                check.add(shortlist.planner.d.t[j].site, gain, cfg.rivals, chainsByPick[k]);
        }
        return check.compare(p, incumbent, cfg, report);
    }
};
} // namespace tiles::mapped
