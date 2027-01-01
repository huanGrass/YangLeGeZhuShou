#pragma once
#include "quotas.hpp"

namespace tiles::mapped {
// Independent of the deal. All alternatives start from the same simulated
// position, including the same draws under any common blocker.
struct Stream {
    u64 x;
    u32 next() {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        return u32(x >> 16);
    }
    int idx(int n) { return int((u64(next()) * n) >> 32); }
    float uniform() { return next() * 0x1.0p-32f; }
    void mix(u8* data, int n) {
        for (int i = n - 1; i > 0; i--) std::swap(data[i], data[idx(i + 1)]);
    }
};
// Shuffle two independent lists of indexes. Moving the second relative to
// the first produces individually uniform permutations and visits each
// possible deck index once per slot in a complete cycle.
struct Balance {
    int n = 0, offset = 0;
    uint16_t a[S], b[S];
    void fresh(Stream& r, int len) {
        n = len;
        offset = 0;
        for (int i = 0; i < n; i++) a[i] = b[i] = uint16_t(i);
        for (int i = n - 1; i > 0; i--) {
            std::swap(a[i], a[r.idx(i + 1)]);
            std::swap(b[i], b[r.idx(i + 1)]);
        }
    }
    void scramble(Stream& r, u8* data, int len) {
        if (len < 2) return;
        if (n != len || offset == n) fresh(r, len);
        u8 buf[S];
        for (int i = 0; i < n; ++i) {
            int j = a[i] + offset;
            buf[i] = data[b[j >= n ? j - n : j]];
        }
        std::memcpy(data, buf, n * sizeof(*data));
        ++offset;
    }
};
struct Pattern {
    Balance plain, color;
};

struct Pool {
    u8 faces[S];
    int n = 0;
    int take() { return n ? faces[--n] : 0; }
};

struct Inventory {
    QuotaPosterior quotas;
    bool conditioned = false;
    int left, base[K], remain[K], missing;
    bool uniform;
    int unknown[K], unseen, rotating[K], choices[K], nchoices, mystery;
    double extra[K][K];

    // Some special boards contain a less regular mix of triples. Use a soft
    // prior around a balanced deck. Given k known copies of a symbol, the
    // relative likelihood for a total of m copies is proportional to C(m,k).
    // The convolution conditions on the exact number of unseen triples.
    static constexpr int maxUnknown = S / 3;
    double mass[K][maxUnknown + 1], density[K][9];
    int range[K];
    bool variable = false;

    // With every kind identified and a perfectly balanced quota list,
    // assigning the extra triples below already gives the exact law.
    // Preserve its draw order and avoid solving a larger assignment.
    static bool balanced(const Public& p, const int* known, int total) {
        const auto& q = p.g->supply;
        if (p.mode != Ordinary || q.kinds < 15 || total != p.g->n) return false;
        const int low = q.baseCount(total);
        if (!low) return false;
        int kinds = 0, extras = (total - low * q.kinds) / 3;
        for (int f = 1; f < K; ++f) {
            const int seen = known[f] + p.used[f];
            if (seen > low + 3 || (f == 17 && seen)) return false;
            if (seen) ++kinds;
            if (seen > low) --extras;
        }
        return kinds == q.kinds && extras >= 0;
    }

    bool posterior(int total, int kinds) {
        if (kinds < 15 || total > S || missing < 1 || missing > maxUnknown) return false;
        const float center = total / (3.f * kinds);
        const int ceiling = (int)std::ceil(center) + 2;
        if (ceiling > 9) return false;
        std::fill(mass[0], mass[0] + missing + 1, 0.);
        mass[0][0] = 1;
        for (int f = 1; f < K; f++) {
            const int k = remain[f], first = (k + base[f]) / 3;
            const int hi = k > 0 ? std::min(missing, std::max(0, ceiling - first)) : 0;
            range[f] = hi;
            double fact = 1.;
            for (int i = 0; i <= hi; i++) {
                int n = (first + i) * 3;
                if (i)
                    for (int j = n - 2; j <= n; j++) fact *= double(j) / (j - k);
                const double d = first + i - center;
                density[f][i] = k ? fact * std::exp(-d * d * 1.6) : 1.;
            }
            for (int i = 0; i <= missing; i++) {
                double s = 0;
                for (int j = 0; j <= std::min(i, hi); j++) s += density[f][j] * mass[f - 1][i - j];
                mass[f][i] = s;
            }
        }
        return mass[K - 1][missing] > 1e-60;
    }
    bool allocate(Stream& r, int* counts, int& need) const {
        for (int f = K - 1; f > 0 && need; --f) {
            if (!range[f]) continue;
            double v = double(r.next()) * 0x1.0p-32 * mass[f][need];
            int picked = -1;
            for (int j = 0; j <= std::min(need, range[f]); j++) {
                double w = density[f][j] * mass[f - 1][need - j];
                if (w > 0) picked = j;
                v -= w;
                if (v < 0) break;
            }
            if (picked < 0) return false;
            counts[f] += 3 * picked;
            need -= picked;
        }
        return !need;
    }

    // The ranker uses only lower bounds from known copies. For a rollout
    // additionally split out the still rotating positions, including kinds
    // never observed. Undo freezes a marked tile just like a regular pick.
    bool fit(const Public& p, bool separate) {
        conditioned = false;
        int known[K]{}, marked[K]{};
        int total = p.active;
        for (int f = 0; f < K; f++) {
            known[f] = p.tray.count[f];
            total += p.used[f];
            rotating[f] = 0;
        }
        for (int i = 0; i < 3; i++)
            for (int k = 0; k < p.reserve[i]; k++) known[p.face[S + 2 * i + k]]++;
        p.known.each([&](int i) {
            if (p.color.test(i)) marked[p.face[i]]++;
            known[p.face[i]]++;
        });
        if (known[0]) return false;
        left = p.active;
        for (int f = 1; f < K; f++) left -= known[f];
        if (left < 0 || left > p.live.count() - p.known.count()) return false;
        if (separate && p.g->supply.present() && !balanced(p, known, total) && quotas.fit(p, known, marked)) {
            conditioned = true;
            return true;
        }
        mystery = nchoices = 0;
        bool separateGold = p.mode == Lightning && separate;
        separate &= p.mode == Color;
        if (p.mode == Color) {
            // A picked color stays frozen even after undo. The live mask
            // and the taken counts partition the original rotating pool.
            int colorTotal = p.color.count(), kinds = 0, slots = 0;
            for (int f = 1; f < K; f++) {
                colorTotal += p.colors[f];
                if (marked[f] || p.colors[f] || ((p.shown >> f) & 1)) {
                    rotating[f] = 3 - p.colors[f] - marked[f];
                    if (rotating[f] < 0) return false;
                    slots += 3 - p.colors[f];
                    kinds++;
                } else if (f <= 16)
                    choices[nchoices++] = f;
            }
            if (!colorTotal || colorTotal > 24 || colorTotal % 3 || kinds > colorTotal / 3)
                return false;
            if (separate) {
                mystery = colorTotal / 3 - kinds;
                if (mystery > nchoices || p.color.count() != slots + 3 * mystery)
                    return false;
                for (int f = 1; f < K; f++) {
                    left -= rotating[f];
                    known[f] -= marked[f] + p.colors[f];
                }
                left -= 3 * mystery;
                total = p.g->n - colorTotal;
            } else if (kinds == colorTotal / 3) {
                for (int f = 1; f < K; f++) {
                    known[f] += rotating[f];
                    left -= rotating[f];
                }
            }
        }
        int kinds = 0;
        unseen = 0;
        for (int f = 1; f < K; f++) {
            remain[f] = known[f] + p.used[f];
            if (remain[f] < 0) return false;
            if (remain[f])
                kinds++;
            else if (f < 17 || p.mode == Lightning)
                unknown[unseen++] = f;
        }
        uniform = (p.mode == Ordinary && kinds >= 15) || (separate && kinds == 15);
        const int mean = total / (3 * std::max(kinds, 15)) * 3;
        missing = left;
        for (int f = 1; f < K; f++) {
            base[f] = (3 - remain[f] % 3) % 3;
            if (uniform && remain[f]) base[f] = std::max(base[f], mean - remain[f]);
            missing -= base[f];
        }
        if (missing < 0 || missing % 3) return false;
        missing /= 3;
        variable = separateGold && posterior(total, kinds);
        uniform &= missing <= std::max(kinds, 15);
        if (!uniform || !missing) return true;

        // For a balanced regular deck, another triple changes the number
        // of possible completions by u! / (u + 3)! for u unseen copies.
        for (int k = 0; k <= missing; k++) extra[0][k] = k == 0;
        for (int f = 1; f < K; f++) {
            extra[f][0] = 1;
            double weight = remain[f] > 0 && mean >= remain[f]
                                ? 1. / ((base[f] + 1.) * (base[f] + 2) * (base[f] + 3))
                                : 0.;
            for (int k = 1; k <= missing; k++)
                extra[f][k] = extra[f - 1][k] + weight * extra[f - 1][k - 1];
        }
        if (extra[K - 1][missing] < 1e-85) uniform = false;
        return true;
    }

    bool draw(Stream& r, Pool& bag, Pool& roll, Pattern& batches) const {
        int count[K]{};
        if (conditioned) {
            int changes[K]{};
            if (!quotas.draw(r, count, changes)) return false;
            for (int f = 1; f < K; ++f) {
                for (int i = 0; i < count[f]; ++i) bag.faces[bag.n++] = f;
                for (int i = 0; i < changes[f]; ++i) roll.faces[roll.n++] = f;
            }
            batches.plain.scramble(r, bag.faces, bag.n);
            batches.color.scramble(r, roll.faces, roll.n);
            return bag.n + roll.n + quotas.fixed.count() == left;
        }
        std::copy(base + 1, base + K, count + 1);
        int need = missing;
        if (variable && !allocate(r, count, need)) return false;
        if (uniform) {
            for (int k = K - 1; k > 0 && need; k--) {
                if (r.uniform() * extra[k][need] >= extra[k - 1][need]) {
                    count[k] += 3;
                    --need;
                }
            }
        }
        // Quotas after a payout are unknown. Prefer underrepresented kinds
        // for whole spare triples. No sampled copy is an observed match.
        if (need) {
            int pool[K], n = 0;
            for (int k = 1; k < K; k++)
                if (remain[k]) pool[n++] = k;
            if (n < 15) {
                int a[K];
                std::copy(unknown, unknown + unseen, a);
                for (int i = unseen; i > 0 && n < 15;) {
                    int ix = r.idx(i);
                    pool[n++] = a[ix];
                    a[ix] = a[--i];
                }
            }
            if (!n) return false;
            for (int i = 0; i < need; i++) {
                int ix = pool[r.idx(n)];
                for (int j = 1; j < 5; j++) {
                    int a = pool[r.idx(n)];
                    if (remain[a] + count[a] < remain[ix] + count[ix]) ix = a;
                }
                count[ix] += 3;
            }
        }
        for (int k = 1; k < K; k++) {
            for (int i = 0; i < count[k]; i++) bag.faces[bag.n++] = k;
            for (int i = 0; i < rotating[k]; i++) roll.faces[roll.n++] = k;
        }
        batches.plain.scramble(r, bag.faces, bag.n);
        if (mystery) {
            int list[K];
            std::copy(choices, choices + nchoices, list);
            for (int k = 0; k < mystery; k++) {
                int j = k + r.idx(nchoices - k);
                std::swap(list[k], list[j]);
                for (int i = 0; i < 3; i++) roll.faces[roll.n++] = list[k];
            }
        }
        batches.color.scramble(r, roll.faces, roll.n);
        return true;
    }
};

// Each hypothetical continuation owns its draws. Only the public
// view is handed to the search at any step of the continuation.
struct World {
    Public p;
    Stream rng;
    u8 hidden[S];
    Mask inactive;
    u64 world;
    bool make(const Public& base, Stream& stream, const Inventory& law, Pattern& batches) {
        p = base;
        rng.x = 0x9e3779b97f4a7c15ull * u64(stream.next() | 1);
        world = 0;
        inactive = {};
        Pool bag, rot;
        if (!law.draw(stream, bag, rot, batches)) return false;

        int options[S], m = 0;
        p.live.each([&](int i) {
            if (law.conditioned && law.quotas.fixed.test(i)) {
                // The timer starts only on exposure. Leave the public
                // face, visibility mask and target list untouched.
                hidden[i] = 17;
            } else if (!p.known.test(i)) {
                options[m++] = i;
            } else
                hidden[i] = p.face[i];
        });
        int holes = m - bag.n - rot.n;
        if (holes < 0 || holes > m) return false;
        // A reward can have removed cards we cannot see. Omit only
        // unobserved slots, without exposing a top absent from this view.
        if (holes) {
            if (!p.paid()) return false;
            int choices = m;
            while (holes && choices) {
                int j = stream.idx(choices);
                int id = options[j];
                options[j] = options[--choices];
                options[choices] = id;
                p.live.clear(id);
                bool possible = true;
                (p.g->slot[id].under & p.live).each([&](int k) {
                    if (!(p.g->slot[k].blockers & p.live).any() && !p.ready.test(k)) possible = false;
                });
                if (possible)
                    holes--;
                else
                    p.live.set(id);
            }
            if (holes) return false;
        }
        for (int k = 0; k < m; k++) {
            int i = options[k];
            if (!p.live.test(i)) continue;
            int f = (p.color.test(i) ? rot : bag).take();
            if (!f) return false;
            hidden[i] = f;
        }
        if (bag.n || rot.n) return false;
        if (p.early() && law.conditioned && !p.items.shuffle) placeInactive(options);
        return true;
    }
    // A shuffle can bury bolts whose timers already ran out. Count only
    // observed uses and expirations, subtract every spent bolt we can
    // locate, then sample the rest outside the protected fixed sites.
    void placeInactive(int* slots) {
        int n = p.expired + p.collected - p.used[17] - p.tray.count[17];
        for (int j = 0; j < 3; ++j)
            for (int k = 0; k < p.reserve[j]; ++k) n -= p.face[S + 2 * j + k] == 17;
        if (n <= 0) return;
        int count = 0;
        p.live.each([&](int i) {
            if (hidden[i] != 17) return;
            if (p.ready.test(i))
                n -= !p.tick[i];
            else if (!p.g->supply.fixed.test(i))
                slots[count++] = i;
        });
        if (n > count) return;
        while (n-- > 0) {
            const int j = rng.idx(count);
            inactive.set(slots[j]);
            slots[j] = slots[--count];
        }
    }
    void expose(int i) {
        p.ready.clear(i);
        p.known.clear(i);
        p.live.clear(i);
        p.face[i] = 0;
        const auto& g = *p.g;
        (g.slot[i].under & p.live).each([&](int j) {
            auto wait = g.slot[j].blockers & p.live;
            if (!wait.any()) {
                p.known.set(j);
                p.ready.set(j);
                p.face[j] = hidden[j];
                if (p.early() && hidden[j] == 17 && !inactive.test(j)) p.tick[j] = 4;
            } else if (!p.known.test(j) && (wait & p.known).any() && g.visible(g.slot[j], p.live)) {
                p.known.set(j);
                p.face[j] = hidden[j];
            }
        });
    }
    void remap(bool rotating) {
        u8 f[S];
        int n = 0;
        Mask pool{};
        p.live.each([&](int i) {
            if (p.early() && hidden[i] == 17 && (!p.ready.test(i) || p.tick[i])) return;
            if (p.color.test(i) == rotating) {
                pool.set(i);
                f[n++] = hidden[i];
            }
        });
        if (n <= 1) return;
        rng.mix(f, n);
        world = rng.x;
        pool.each([&](int i) {
            hidden[i] = f[--n];
            // Every bolt in the shuffled pool has already lost its timer.
            if (p.early() && hidden[i] == 17) inactive.set(i);
            world = (world ^ (u64(hidden[i]) * 113 + i)) * 0x9e3779b97f4a7c15ull;
            // A recalled tile can be covered again after undo. A redraw
            // invalidates its old face until the tile is visible again.
            if (rotating && p.known.test(i) && !p.ready.test(i)) {
                const auto& t = p.g->slot[i];
                if (!p.g->visible(t, p.live) || !(t.blockers & p.known).any()) {
                    p.known.clear(i);
                    p.face[i] = 0;
                }
            }
            if (p.known.test(i)) p.face[i] = hidden[i];
        });
    }
    // Simulate earning the bonus with a hypothetical deck. Matching copies
    // leave the board uniformly; reserve copies only cover a shortfall.
    bool reward() {
        auto& h = p.tray;
        p.undo = -1;
        u8 count[K]{};
        if (!h.n) {
            if (!p.live.any()) return true;
            int j = rng.idx(p.live.count());
            p.live.each([&](int i) {
                if (j-- == 0) count[hidden[i]] = 3;
            });
        }
        int n = h.n;
        for (int f = 1; f < K; f++) {
            if (h.count[f]) count[f] = 3 - h.count[f];
            if (!count[f]) continue;
            int matching[S], m = 0, need = count[f];
            p.live.each([&](int i) {
                if (hidden[i] == f) matching[m++] = i;
            });
            while (need && m) {
                int j = rng.idx(m);
                int x = matching[j];
                matching[j] = matching[--m];
                p.live.clear(x);
                p.ready.clear(x);
                p.known.clear(x);
                p.face[x] = 0;
                --need;
                n++;
            }
            for (int j = 0; j < 3 && need; j++) {
                for (int i = 0; i < p.reserve[j] && need;) {
                    int a = S + 2 * j + i;
                    if (p.face[a] != f) {
                        i++;
                        continue;
                    }
                    if (i + 1 < p.reserve[j]) p.face[a] = p.face[a + 1];
                    p.face[p.top(j)] = 0;
                    --p.reserve[j];
                    --need;
                    n++;
                }
            }
            if (need) return false;
            p.used[f] += 3;
        }
        p.active -= n;
        h = {};
        p.ready = {};
        p.known = {};
        std::fill(std::begin(p.tick), std::end(p.tick), u8(0));
        p.live.each([&](int i) {
            auto& s = p.g->slot[i];
            auto b = s.blockers & p.live;
            if (!b.any()) p.ready.set(i);
            if (!b.any() || ((b & p.known).any() && p.g->visible(s, p.live))) {
                p.known.set(i);
                p.face[i] = hidden[i];
            } else
                p.face[i] = 0;
        });
        world = rng.x;
        return true;
    }
    int takeBolt(int a) {
        int hit = 0;
        p.ready.each([&](int i) {
            if (!p.tick[i]) return;
            if (a == i) {
                hit = 1;
                p.tick[i] = 0;
            } else if (--p.tick[i] == 0)
                ++p.expired;
        });
        p.collected += hit;
        return hit && p.collected == 10;
    }

    bool step(int a) {
        auto& h = p.tray;
        auto& items = p.items;
        if (a >= 0) {
            if (h.n >= 7 || a >= R || !p.face[a]) return false;
            int f = p.face[a];
            bool win = p.early() && takeBolt(a);
            p.undo = a;
            p.undoFace = f;
            p.lastUndo = -1;
            if (a >= S) {
                if (a != p.top(p.handColumn(a))) return false;
                p.reserve[p.handColumn(a)]--;
                p.face[a] = 0;
            } else {
                if (!p.ready.test(a)) return false;
                if (p.color.test(a)) {
                    p.color.clear(a);
                    p.colors[f]++;
                }
                expose(a);
            }
            if (h.push(f)) {
                p.active -= 3;
                p.used[f] += 3;
                p.undo = -1;
                if (p.mode == Color) remap(true);
            }
            if (win) return reward();
            return true;
        }
        p.lastUndo = -1;
        if (a == MOVE || a == REVIVE) {
            if (h.n < 3 || !(a == MOVE ? items.move : items.revive)) return false;
            if (a == MOVE)
                items.move = false;
            else
                items.revive = false;
            for (int i = 0; i < 3; i++) {
                if (p.reserve[i] >= 2) return false;
                p.reserve[i]++;
                p.face[p.top(i)] = h.face[i];
            }
            h.park();
            p.undo = -1;
        } else if (a == SHUFFLE) {
            if (!items.shuffle) return false;
            items.shuffle = false;
            remap(false);
            // A regular shuffle leaves the rotating pool in place.
            p.known = p.known & p.color;
            p.known |= p.ready;
            p.live.each([&](int i) {
                const auto& t = p.g->slot[i];
                if (p.known.test(i) || (p.g->visible(t, p.live) && (t.blockers & p.known).any())) {
                    p.known.set(i);
                    p.face[i] = hidden[i];
                } else
                    p.face[i] = 0;
            });
        } else if (a == UNDO) {
            if (!items.undo || p.undo < 0 || p.undoFace <= 0) return false;
            int i = p.undo, f = p.undoFace;
            if (!h.count[f]) return false;
            int q = 0;
            while (q < h.n && h.face[q] != f) ++q;
            if (q >= h.n) return false;
            h.n--;
            h.count[f]--;
            for (; q < h.n; q++) h.face[q] = h.face[q + 1];
            items.undo = false;
            p.lastUndo = i;
            p.undo = -1;
            p.face[i] = f;
            if (i >= S) {
                if (p.reserve[p.handColumn(i)] >= 2) return false;
                p.reserve[p.handColumn(i)]++;
            } else {
                p.live.set(i);
                p.known.set(i);
                p.ready.set(i);
                hidden[i] = f;
                (p.g->slot[i].under & p.ready).each([&](int j) { p.ready.clear(j); });
            }
        } else
            return false;
        return true;
    }
};
// Equal public states share a move inside one comparison. The world tag
// is checked separately when deciding whether two paths have converged.
inline u64 quickHash(const Public& p) {
    u64 v = u64(p.active) * 0x1c69b3f74ac4ae35ull +
            (p.items.move * 4 + p.items.revive * 8 + p.items.shuffle * 2 + p.items.undo);
    auto mix = [&](u64 a) {
        v = (v ^ a) * 0x2545f4914f6cdd1dull;
        v ^= v >> 31;
    };
    for (int i = 0; i < W; i++) mix(p.live.x[i]);
    for (int i = 0; i < W; i++) mix(p.ready.x[i]);
    u64 a = 0;
    memcpy(&a, p.tray.count, 8);
    mix(a);
    memcpy(&a, p.tray.count + 8, 8);
    mix(a);
    if (p.items.move || p.items.revive) {
        a = 1;
        for (int i = 0; i < p.tray.n; i++) a = (a << 5) + p.tray.face[i];
        mix(a);
    }
    if (p.early()) {
        mix(p.collected);
        p.ready.each([&](int i) {
            if (p.tick[i]) mix(i * 8 + p.tick[i]);
        });
    }
    mix(p.tray.count[16] * 3 + p.tray.count[17] + 9 * p.tray.n + 128 * (p.lastUndo + 2));
    if (p.items.undo) mix(1 + p.undo + R * (p.undo < 0 ? 0 : p.undoFace));
    a = 0;
    memcpy(&a, p.face + S, 6);
    mix(a);
    p.known.each([&](int i) { mix(u64(i) * 32 + p.face[i]); });
    return v;
}
} // namespace tiles::mapped
