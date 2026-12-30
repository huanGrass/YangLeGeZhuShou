#pragma once
#include "opening.hpp"
#include <array>
namespace tiles::mapped {
// Each bit in this smaller set indexes a face seen in this position.
struct Bits {
    u64 x, y;
    void add(int i) { (i < 64 ? x : y) |= 1ull << (i & 63); }
    void erase(int i) { (i < 64 ? x : y) &= ~(1ull << (i & 63)); }
    bool has(int i) const { return (i < 64 ? x : y) >> (i & 63) & 1; }
    int count() const { return pop(x) + pop(y); }
    bool lacks(Bits m) const { return (m.x & ~x) | (m.y & ~y); }
    bool operator==(Bits b) const { return x == b.x && y == b.y; }
    Bits operator|(Bits b) const { return {x | b.x, y | b.y}; }
    template <class F> void each(F f) const {
        for (u64 a = x; a; a &= a - 1) f(firstBit(a));
        for (u64 a = y; a; a &= a - 1) f(64 + firstBit(a));
    }
};
#if defined(__POPCNT__) || defined(__aarch64__)
inline int cnt(u32 k) { return pop(k); }
#else
constexpr auto nbits = [] {
    std::array<u8, 512> bits{};
    for (int i = 1; i < 512; i++) bits[i] = u8(bits[i >> 1] + (i & 1));
    return bits;
}();
inline int cnt(u32 k) { return nbits[k & 511] + nbits[k >> 9]; }
#endif
// These settings mirror the visible-only policy for short continuations.
// A transfer is a planning allowance. The next actual move still has to pass
// the real seven-slot check and the caller's tray safeguards.
struct Options {
    int width = 28, steps = 14, forced = -1;
    bool transfer = false, guard = false;
    enum class Style { Standard, Opening, Narrow } style = Style::Standard;
    const PileOpening::Branches* branches = nullptr;
    float cover = -2, debt = -.72f, pay = -48;
    bool late, tail, focus, reserve;
};
inline Options base(const Public& p) {
    Options opt;
    opt.late = p.active <= 108;
    opt.tail = p.active <= 96;
    opt.transfer = p.mode == Ordinary && (p.items.move || p.items.revive) && p.active <= 132;
    opt.reserve = p.mode != Ordinary && opt.late;
    opt.guard = p.mode != Ordinary;
    opt.focus = p.mode == Color && p.color.count() > 1 && p.active >= 108;
    return opt;
}
// A second scoring rule for the interlocked piles. Penalize loading
// the tray against an anticipated transfer until later in the round.
inline Options narrowPlan(const Public& p) {
    Options o = base(p);
    o.style = Options::Style::Narrow;
    o.transfer = (p.items.move || p.items.revive) && p.active <= 77;
    return o;
}

struct Tile {
    int site, f;
    u32 bit, hash;
    float gain, firstBonus;
    Bits need, release;
    bool ready, leaf, stored, marked;
};
struct Desk {
    Tile t[128];

    int ix[R], n, r;

    float load[S];

    int held[K], free[K], total[K];
    Bits top;
    u32 one, two, solo, duo;
    bool prepare(const Public& p, const Options& opt) {
        const auto& g = *p.g;
        if (p.known.count() > 120 || p.ready.count() > 57) return false;
        n = 0;
        std::fill(ix, ix + R, -1);
        std::fill(total, total + K, 0);
        std::fill(free, free + K, 0);
        top = {};
        one = two = solo = duo = 0;

        for (int k = 0; k < K; k++) {
            held[k] = p.tray.count[k];
            if (held[k] == 1) one |= 1u << k;
            if (held[k] == 2) two |= 1u << k;
        }

        auto add = [&](int i, bool ready) {
            if (!p.face[i]) return;
            auto& a = t[n];
            a = {};
            ix[i] = n;
            a.site = i;
            a.f = p.face[i];
            a.bit = 1u << a.f;
            a.stored = i >= S;
            a.marked = i < S && p.color.test(i);
            a.ready = ready;
            u32 h = (n + 1) * 0x9e3779b9u;
            h = (h ^ (h >> 16)) * 0x85ebca6bu;
            a.hash = h ^ (h >> 13);
            if (ready) {
                top.add(n);
                solo |= a.bit;
                if (++free[a.f] >= 2) duo |= a.bit;
            }
            total[a.f]++;
            n++;
        };
        p.ready.each([&](int i) { add(i, true); });
        for (int j = 0; j < 3; j++)
            if (p.reserve[j]) add(p.top(j), true);
        r = n;
        p.known.each([&](int i) {
            if (!p.ready.test(i)) add(i, false);
        });
        for (int j = 0; j < 3; j++)
            if (p.reserve[j] == 2) add(p.top(j) - 1, false);
        if (!r) return false;
        std::fill(load, load + g.n, 1);
        PileOpening plan;
        if (opt.style == Options::Style::Opening) plan.inspect(p, opt.branches);
        int main = 0;
        p.live.reverse([&](int i) {
            auto& s = g.slot[i];
            s.distribute(i, load, p.live);
            if (opt.focus) main = std::max(main, s.span);
        });
        // Unseen blockers block the entire route. A projected match can
        // never start from a face that is not currently selectable.
        for (int i = r; i < n; i++) {
            auto& a = t[i];
            if (a.stored) {
                if (ix[a.site + 1] < 0) continue;
                a.need.add(ix[a.site + 1]);
            } else {
                auto& s = g.slot[a.site];
                auto b = s.blockers & p.live;
                if (b.count() > (opt.steps - 1)) continue;
                bool ok = true;
                b.each([&](int j) {
                    if (ix[j] < 0)
                        ok = false;
                    else
                        a.need.add(ix[j]);
                });
                if (!ok) continue;
            }
            a.need.each([&](int j) { t[j].release.add(i); });
        }
        for (int j = 0; j < n; j++) {
            auto& a = t[j];
            int i = a.site;
            if (a.stored) {
                a.leaf = !a.release.count();
                a.gain = opt.style == Options::Style::Opening ? PileOpening::reserveGain(a.leaf)
                         : opt.style == Options::Style::Narrow
                             ? 1.26472068f + 1.81634665f + (a.leaf ? -0.812873662f : 0)
                         : opt.reserve ? -2.f + 2.8f - 1.f
                                       : -2.f;
                continue;
            }
            const auto& s = g.slot[i];
            int work = s.work;
            if (p.paid()) work = (s.below & p.live).count();
            a.leaf = !work && !a.marked && !p.tick[i];
            int open = 0;
            (s.children & p.live).each([&](int u) { open += g.slot[u].covering(p.live) == 1; });
            if (opt.style == Options::Style::Narrow) {
                // Coefficients here and in expand() were fitted together on
                // simulated games, using only visible features for decisions.
                // Separate newly available tops from faces seen only at a corner.
                float v = 2.52660632f * sqrtf(std::max(0.f, load[i] - 1)) + 1.66831827f * s.height +
                          3.96024442f * sqrtf(work);
                if (s.blind) v *= 1.96731877f;
                const auto seen = a.ready ? PileOpening::exposes(p, i) : PileOpening::Exposures{};
                const int hidden = seen.selectable, corner = seen.corner;
                float late = std::clamp((102 - p.active) / 60.f, 0.f, 1.f);
                if (PileOpening::central(s)) {
                    v += 7.08228874f + 4.60797453f * late;
                    if (s.children.count() >= 2) v -= 2.38942528f;
                } else if (!s.blind)
                    v -= 0.145122856f;
                a.gain = v + 1.14219046f * open - 2.20019031f * hidden + 3.72689486f * corner +
                         1.26472068f + (a.leaf ? -0.812873662f : 0);
                a.firstBonus = 0.0543082766f * v + 0.943632007f * hidden - 3.76009989f * corner +
                               0.97378695f * open + 3.58724594f * (held[a.f] == 1) -
                               1.38000178f * (held[a.f] == 2) + 2.16902447f * (free[a.f] + held[a.f] >= 3) -
                               2.18577957f * (held[a.f] > 0 && total[a.f] + held[a.f] < 3) +
                               4.45520306f * (a.leaf);
                continue;
            }
            if (opt.style == Options::Style::Opening) {
                auto score = plan.rate(p, i, load[i], a.ready, open, held[a.f], free[a.f], total[a.f]);
                a.gain = score.gain;
                a.firstBonus = score.bonus;
                continue;
            }
            float v = sqrtf(std::max(0.f, load[i] - 1)) + .2f * s.height + .9f * open + 2 * sqrtf(work);
            if (s.blind) v *= 1.5f;
            if (opt.focus && s.span > .75f * main) v *= 1.55f;
            if (opt.reserve) {
                if (!work)
                    v -= p.mode == Color ? 6 : 1;
                else if (p.mode == Color && work <= 6)
                    v -= 2 / sqrtf(work);
            }
            a.gain = v * (opt.late ? 1.f : 1.18f) - 2;
            if (p.early()) {
                a.gain = v * .82f - 1.4f;
                if (p.tick[i]) a.gain += p.collected == 9 ? 4.f : 5.f;
            }
        }
        return true;
    }
};

constexpr int MAXBEAM = 48;
// Only the opening search retains the first few local indices of its
// winning route. The ordinary simulations never consult this field.
using OpeningPrefix = std::array<u8, ReviewScores::maxPicks>;
struct Cursor {
    Bits got, tops;
    u32 one, two, solo, duo, key;
    u8 stock[K];
    OpeningPrefix prefix;
    int load, first;
    bool parked;
    float sum;
};
struct PlanTag {
    int len, cost, load, secure, hold, unsupported, solo, duo, top, park;

    Bits got;
};
struct Pick {
    PlanTag path[64];
    OpeningPrefix prefix;
    float ceil[3];

    float best[64];
    float score;
    int chosen, layers, clears;
    float track[5][12];
    void reset(bool details) {
        score = -1e20f;
        chosen = -1;
        layers = clears = 0;
        for (auto& a : best) a = -1e20f;
        if (!details) return;
        for (auto& x : path) x.len = 0;
        for (auto& v : ceil) v = -1e10f;
        for (auto& row : track) {
            for (auto& v : row) v = 0;
            row[0] = -1e8f;
        }
    }
};
struct Beam {
    Cursor a[MAXBEAM], b[MAXBEAM];
    // The stamp is local to this solver and distinguishes beam layers.
    int key[4096]{}, stamp = 0;
    int debt(u32 one, u32 two, u32 solo, u32 duo, int load, int cap) {
        int d = load - 2 * cnt(two & solo);
        if (d < cap - 1) d -= cnt(one & duo);
        return d;
    }
    template <bool details = false>
    void search(const Desk& g, const Public& p, const Options& opt, Pick& pick) {
        using Style = Options::Style;
        switch (opt.style) {
        case Style::Opening:
            return expand<details, Style::Opening>(g, p, opt, pick);
        case Style::Narrow:
            return expand<details, Style::Narrow>(g, p, opt, pick);
        case Style::Standard:
            return expand<details, Style::Standard>(g, p, opt, pick);
        }
    }
    template <bool details, Options::Style style>
    void expand(const Desk& g, const Public& p, const Options& opt, Pick& pick) {

        const int width = std::min(opt.width, MAXBEAM), horizon = opt.steps;
        const int cap = opt.transfer ? 10 : 7;
        pick.reset(details);
        // A free leaf cannot uncover another tile. Only visit it when a
        // pair can clear or a held single has two playable copies.
        Bits advancing{}, faces[K]{};
        for (int i = 0; i < g.n; ++i) {
            faces[g.t[i].f].add(i);
            if (!g.t[i].leaf) advancing.add(i);
        }
        // Keep the next layer's scores contiguous for minimum scans.
        float scores[MAXBEAM];
        auto beam = a, out = b;
        auto& root = beam[0];
        root = {};
        root.load = p.tray.n;
        root.tops = g.top;
        root.one = g.one;
        root.two = g.two;
        root.solo = g.solo;
        root.duo = g.duo;
        for (int k = 0; k < K; k++) root.stock[k] = g.free[k];
        const int begin = debt(g.one, g.two, g.solo, g.duo, root.load, cap);
        const int initial = cnt(g.solo), opens = cnt(g.duo);
        int size = 1;
        float discount = 1;
        if (stamp > 1000000000) {
            std::fill(key, key + 4096, 0);
            stamp = 0;
        }
        for (int step = 0; step < horizon; step++) {
            stamp += MAXBEAM;
            int num = 0;
            float worst = -1e24f;
            int low = -1;
            for (int j = 0; j < size; j++) {
                const auto& s = beam[j];
                u32 leaves = 0, stored = 0;
                Bits visit = s.tops;
                const bool mustClear = s.load >= cap - 1 || (!step && s.load == 6 && !p.items.revive);
                if (step == 0 && opt.forced >= 0) {
                    if (mustClear && !(s.two & g.t[opt.forced].bit)) continue;
                    visit = {};
                    visit.add(opt.forced);
                } else {
                    u32 useful = s.two & s.solo;
                    if (!mustClear) useful |= s.one & s.duo;
                    Bits allowed = mustClear ? Bits{} : advancing;
                    for (; useful; useful &= useful - 1) allowed = allowed | faces[firstBit(useful)];
                    visit.x &= allowed.x;
                    visit.y &= allowed.y;
                }
                visit.each([&](int i) {
                    const auto& t = g.t[i];
                    int f = t.f;
                    u32 bit = t.bit;
                    if (!step && t.site == p.lastUndo) return;
                    const bool clear = bool(s.two & bit);
                    if (t.leaf && (step > 0 || opt.forced == -1)) {
                        auto& mask = t.stored ? stored : leaves;
                        if (mask & bit) return;
                        mask |= bit;
                    }
                    const int after = s.load + (clear ? -2 : 1);
                    const bool park = opt.transfer && after >= 7;
                    const int first = step ? s.first : i;
                    const u32 one = (s.one & ~bit) | (bit & ~(s.one | s.two)),
                              two = (s.two & ~bit) | (s.one & bit);
                    u32 solo = s.solo, duo = s.duo;
                    Bits got = s.got, ready = s.tops;
                    got.add(i);
                    ready.erase(i);
                    auto avail = s.stock[f] - 1;
                    if (avail < 2) {
                        duo &= ~bit;
                        if (!avail) solo &= ~bit;
                    }
                    int opened = 0;
                    u8 stock[K];
                    if (t.release.x | t.release.y)
                        t.release.each([&](int u) {
                            const auto& child = g.t[u];
                            if (got.lacks(child.need)) return;
                            if (!opened++) {
                                memcpy(stock, s.stock, K);
                                stock[f] = avail;
                            }
                            u32 v = child.bit;
                            int h = child.f;
                            ready.add(u);
                            solo |= v;
                            if (++stock[h] >= 2) duo |= v;
                        });
                    int d = debt(one, two, solo, duo, after, cap);
                    float reward, value;
                    if constexpr (style == Options::Style::Narrow) {
                        float gain = t.gain - 1.04483008f * opened;
                        if (park && !s.parked) gain -= 61.8577843f;
                        reward = s.sum + discount * gain + (step ? 0 : t.firstBonus);
                        value = reward - 2.26409292f * d * d - 0.118761785f * d + 1.95132232f * after +
                                3.20702362f * cnt(two) + 1.33834291f * cnt(one & solo & ~duo) -
                                3.36694455f * cnt(one & ~solo) + 3.01244593f * cnt(two & ~solo) -
                                0.951359987f * (cnt(solo) - initial) + 0.869860053f * (cnt(duo) - opens) +
                                4.12417603f * (ready.count() - g.r) + 5.69073582f * cnt(two & solo) -
                                3.36755276f * cnt(one & duo);
                        value -= 1.46128833f * std::max(0, after - 4);
                    } else if constexpr (style == Options::Style::Opening) {
                        float gain = t.gain + 0.547114491f * opened;
                        if (park && !s.parked) gain -= 51.4345551f;
                        reward = s.sum + discount * gain + (step ? 0.f : t.firstBonus);
                        // Distinguish pairs that can be cashed in now from
                        // those that still need another face to be revealed.
                        value = reward - 2.38519764f * d * d + 1.46878898f * d - 1.23064876f * after +
                                1.47118676f * cnt(two) + 3.4875524f * cnt(one & solo & ~duo) -
                                4.31131315f * cnt(one & ~solo) - 4.50165462f * cnt(two & ~solo) +
                                0.342362344f * (cnt(solo) - initial) + 1.73089731f * (cnt(duo) - opens) +
                                3.40791965f * (ready.count() - g.r) + 4.79723215f * cnt(two & solo) +
                                0.232114241f * cnt(one & duo);
                        value -= 2.66240048f * std::max(0, after - 4);
                    } else {
                        float gain = t.gain + opt.cover * opened;
                        if (park && !s.parked) gain += opt.pay;
                        reward = s.sum + discount * gain;
                        value = reward + opt.debt * d * d - .24f * after;
                        if (opt.late) value -= 3.f * cnt(one & ~solo);
                        if (opt.tail) value += -.8f * (cnt(solo) - initial) + 1.1f * (cnt(duo) - opens);
                    }
                    if constexpr (details) {
                        auto& q = pick.path[first];
                        if (value > pick.best[first]) {
                            pick.best[first] = value;
                            q.got = got;
                            q.len = step + 1;
                            q.cost = d;
                            q.load = after;
                            q.secure = cnt(two & solo);
                            q.hold = cnt(one & duo);
                            q.unsupported = cnt(one & ~solo);
                            q.solo = cnt(solo) - initial;
                            q.duo = cnt(duo) - opens;
                            q.top = ready.count();
                            q.park = park || s.parked;
                        }
                        if (step < 3) {
                            pick.ceil[0] = std::max(pick.ceil[0], value);
                        }
                        if (step < 6) {
                            pick.ceil[1] = std::max(pick.ceil[1], value);
                        }
                        if (step < 9) {
                            pick.ceil[2] = std::max(pick.ceil[2], value);
                        }
                        if (opt.forced >= 0) {
                            int n = (step + 1 + p.tray.n - after) / 3;
                            auto& row = pick.track[std::min(n, 4)];
                            if (value > row[0]) {
                                row[0] = value;
                                row[1] = d;
                                row[2] = after;
                                row[3] = float(step + 1 - 3 * n);
                                row[4] = cnt(one & ~solo);
                                row[5] = cnt(two & ~solo);
                                row[6] = cnt(one & solo & ~duo);
                                row[7] = cnt(two & solo);
                                row[8] = cnt(solo) - initial;
                                row[9] = cnt(duo) - opens;
                                row[10] = park || s.parked;
                                row[11] = ready.count() - g.r;
                            }
                        }
                    } else {
                        pick.best[first] = std::max(value, pick.best[first]);
                    }
                    auto remember = [&](OpeningPrefix& dest) {
                        if constexpr (style == Options::Style::Opening) {
                            dest = s.prefix;
                            if (step < ReviewScores::maxPicks) dest[step] = u8(i);
                        }
                    };
                    if (value > pick.score) {
                        remember(pick.prefix);
                        pick.score = value;
                        pick.chosen = first;
                        pick.layers = step + 1;
                        pick.clears = (step + 1 + p.tray.n - after) / 3;
                    }
                    if (value <= worst || step == horizon - 1) return;
                    u32 hash = s.key ^ t.hash;
                    int k = hash & 4095;
                    int pos = key[k] - stamp;
                    if (pos >= 0 && out[pos].key == hash && out[pos].got == got &&
                        out[pos].parked == (park || s.parked)) {
                        if (scores[pos] >= value) return;
                    } else {
                        pos = num < width ? num++ : low;
                        key[k] = stamp + pos;
                    }
                    auto& h = out[pos];
                    remember(h.prefix);
                    h.got = got;
                    h.tops = ready;
                    h.one = one;
                    h.two = two;
                    h.solo = solo;
                    h.duo = duo;
                    h.sum = reward;
                    h.load = after;
                    h.first = first;
                    scores[pos] = value;
                    h.key = hash;
                    h.parked = park || s.parked;
                    if (opened)
                        memcpy(h.stock, stock, K);
                    else {
                        memcpy(h.stock, s.stock, K);
                        h.stock[f] = avail;
                    }
                    if (num == width && (low < 0 || pos == low)) {
                        low = 0;
                        worst = scores[0];
                        for (int i = 1; i < num; ++i) {
                            low = scores[i] < worst ? i : low;
                            worst = std::min(worst, scores[i]);
                        }
                    }
                });
            }
            if (!num) break;
            size = num;
            discount *= style == Options::Style::Opening  ? PileOpening::discount
                        : style == Options::Style::Narrow ? 0.961946964f
                                                          : .96f;
            std::swap(beam, out);
        }
        if (opt.forced < 0 && pick.score <= opt.debt * begin * begin - .24f * p.tray.n) pick.chosen = -1;
    }
};
inline int fallback(const Desk& d, const Public& p, const Options& opt, Beam& beam, Pick& pick,
                    ReviewScores* report = nullptr) {
    const int load = p.tray.n;
    const auto m = p.items;

    int choice = pick.chosen;
    auto legal = [&](int i) {
        auto& t = d.t[i];
        if (p.tray.count[t.f] == 2) return true;

        u32 one = d.one, two = d.two;
        u32 clear = (one & t.bit) | two;
        if (load == 5 && (opt.guard || opt.transfer)) {
            if (two & d.solo) return true;
            if ((one & t.bit) && d.free[t.f] >= 2) return true;
            bool ok = false;
            t.release.each([&](int j) {
                if (d.t[j].need.count() == 1 && d.t[j].bit & clear) ok = true;
            });
            return ok;
        }
        return load < 6 || m.revive;
    };
    auto beamChoice = [&]() {
        if (report) {
            report->clear();
            for (int j = 0; j < d.r; j++)
                if (pick.best[j] > -1e20f && legal(j)) report->set(d.t[j].site, pick.best[j]);
            if (opt.branches && opt.style == Options::Style::Opening) {
                for (int k = 0; k < std::min(ReviewScores::maxPicks, pick.layers); k++) {
                    const auto& tile = d.t[pick.prefix[k]];
                    if (!tile.ready || tile.stored || p.g->slot[tile.site].blind) break;
                    report->prefix[k] = tile.site;
                }
            }
        }
        return d.t[pick.chosen].site;
    };
    if (choice >= 0 && legal(choice)) return beamChoice();
    int first = -1;
    float score = -1e15f;
    for (int j = 0; j < d.r; j++) {
        auto& a = d.t[j];
        int h = d.held[a.f], f = a.f;
        auto value = a.gain + 1.5f * h + .6f * (d.free[f] - 1);
        if (a.site == p.lastUndo) value -= 35;
        if (3 - h <= 7 - load && h + d.free[f] >= 3) value += 120;
        if (report) report->set(a.site, value);
        if (value > score) {
            score = value;
            first = a.site;
        }
    }
    if (first >= 0 && score > 80) return first;
    if (load >= 5) {
        if (m.move && !m.revive) return MOVE;
        if (m.shuffle && !m.revive && p.ready.any()) {
            if (m.undo && p.undo >= 0 && p.tray.count[p.undoFace] == 1) return UNDO;
            return SHUFFLE;
        }
        if (m.undo && !m.shuffle && !m.revive && p.undo >= 0) return UNDO;
        if (m.revive) {
            auto ext = opt;
            ext.transfer = true;
            ext.pay = 0;
            ext.cover = 0;
            ext.debt = -1.4f;
            beam.search(d, p, ext, pick);
            if (pick.chosen >= 0) return beamChoice();
        }
    }
    if (load < 6 || m.revive) return first < 0 ? STOP : first;
    return STOP;
}
struct Strategy {
    Desk d;
    Beam b;
    Pick pick;
};
} // namespace tiles::mapped
