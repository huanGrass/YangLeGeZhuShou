#pragma once

// Occurrences in a verified template are numbered in topological order.
// Geometry is immutable. The public position has no face for an unseen card.
// Storage is bounded so a large or inconsistent capture can use the JS policy.
#include <algorithm>
#include <array>
#include <iterator>
#include <limits>
#include <cstddef>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <utility>
#include <vector>
#if defined(_MSC_VER) && !defined(__clang__)
#include <intrin.h>
#endif

namespace tiles::mapped {
using u8 = uint8_t;
using u32 = uint32_t;
using u64 = uint64_t;
constexpr int S = 320; // board occurrences
constexpr int W = S / 64;
constexpr int R = S + 6; // two transfers into three reserve columns
constexpr int K = 18;    // unknown, sixteen regular faces, lightning

// Output only. Indices are template slots (including reserve tops), never
// local beam indices. A skipped or pruned move has no comparable score.
struct ReviewScores {
    static constexpr int maxPicks = 6;
    std::array<float, R> values;
    std::array<int32_t, maxPicks> prefix;
    void clear() {
        values.fill(std::numeric_limits<float>::quiet_NaN());
        prefix.fill(-1);
    }
    void set(int site, float value) {
        if (site >= 0 && site < R) values[site] = value;
    }
};

#if defined(_MSC_VER) && !defined(__clang__)
inline int pop(u64 x) {
    x -= (x >> 1) & 0x5555555555555555ull;
    x = (x & 0x3333333333333333ull) + ((x >> 2) & 0x3333333333333333ull);
    return int((((x + (x >> 4)) & 0x0f0f0f0f0f0f0f0full) * 0x0101010101010101ull) >> 56);
}
inline int firstBit(u64 x) {
    unsigned long i;
    if (_BitScanForward(&i, u32(x))) return int(i);
    _BitScanForward(&i, u32(x >> 32));
    return int(i + 32);
}
inline int lastBit(u64 x) {
    unsigned long i;
    if (_BitScanReverse(&i, u32(x >> 32))) return int(i + 32);
    _BitScanReverse(&i, u32(x));
    return int(i);
}
#else
inline int pop(u64 x) {
    return __builtin_popcountll(x);
}
inline int firstBit(u64 x) {
    return __builtin_ctzll(x);
}
inline int lastBit(u64 x) {
    return 63 - __builtin_clzll(x);
}
#endif

struct Mask {
    u64 x[W];
    void set(int i) { x[i >> 6] |= u64(1) << (i & 63); }
    void clear(int i) { x[i >> 6] &= ~(u64(1) << (i & 63)); }
    bool test(int i) const { return (x[i >> 6] >> (i & 63)) & 1; }
    bool any() const {
        u64 a = 0;
        for (auto k : x) a |= k;
        return a;
    }
    int count() const {
        int t = 0;
        for (auto k : x) t += pop(k);
        return t;
    }
    Mask operator&(const Mask& b) const {
        Mask m;
        for (int i = 0; i < W; i++) m.x[i] = x[i] & b.x[i];
        return m;
    }
    Mask& operator|=(const Mask& b) {
        for (int i = 0; i < W; i++) x[i] |= b.x[i];
        return *this;
    }
    template <class F> void each(F f) const {
        for (int i = 0; i < W; i++)
            for (auto a = x[i]; a; a &= a - 1) f(64 * i + firstBit(a));
    }
    template <class F> void reverse(F f) const {
        for (int i = W; i-- > 0;)
            for (auto a = x[i]; a;) {
                int k = lastBit(a);
                f(64 * i + k);
                a ^= u64(1) << k;
            }
    }
};

struct Slot {
    int x, y;
    bool blind;
    Mask blockers, covers[4], parents, children, ancestors, below, under;
    int span, work, depth, height;
    int single, word;
    int covering(const Mask& live) const {
        if (single >= 0) return live.test(single);
        if (word >= 0) return pop(live.x[word] & parents.x[word]);
        return (parents & live).count();
    }
    void distribute(int i, float* load, const Mask& live) const {
        if (single >= 0) {
            if (live.test(single)) load[single] += load[i];
        } else if (word >= 0) {
            u64 a = parents.x[word] & live.x[word];
            if (a) {
                float w = load[i] / pop(a);
                for (; a; a &= a - 1) load[word * 64 + firstBit(a)] += w;
            }
        } else {
            auto ps = parents & live;
            int n = ps.count();
            if (n) {
                float w = load[i] / n;
                ps.each([&](int j) { load[j] += w; });
            }
        }
    }
    float root;
};
// Optional cloud metadata, independent of local symbol numbers. Every
// rotating copy is already included in its pair's initial total.
struct Supply {
    struct Pair {
        int total, rotating;
    } pairs[16];
    int kinds, changes, gold;
    Mask fixed;

    bool present() const { return kinds || gold; }

    // read() has already checked the sum. Only ordinary quotas that
    // differ by at most one triple have a common base count.
    int baseCount(int size) const {
        if (!kinds || changes || gold) return 0;
        const int low = 3 * (size / (3 * kinds));
        for (const auto& pair : pairs)
            if (pair.total && pair.total != low && pair.total != low + 3) return 0;
        return low;
    }

    bool read(const int32_t* words, size_t length, int size) {
        *this = {};
        if (length < 3) return false;
        const int count = words[0], random = words[1], bolts = words[2];
        if (count < 0 || count > 16 || random < 0 || random > size || bolts < 0 ||
            bolts > size - random || length != size_t(3 + 2 * count + bolts))
            return false;
        gold = random + bolts;
        if (gold % 3) return false;
        int sum = gold;
        for (int i = 0; i < count; i++) {
            int total = words[3 + 2 * i], rotating = words[4 + 2 * i];
            if (total <= 0 || total > size || total % 3 || rotating < 0 || rotating > total)
                return false;
            pairs[i] = {total, rotating};
            sum += total;
            changes += rotating;
        }
        if (sum != size || changes > 24 || (changes && gold)) return false;
        for (int i = 0; i < bolts; ++i) {
            const int slot = words[3 + 2 * count + i];
            if (slot < 0 || slot >= size || fixed.test(slot)) return false;
            fixed.set(slot);
        }
        kinds = count;
        return true;
    }
};
struct Layout {
    int n;
    Slot slot[S];
    Supply supply;

    // Keep all physical overlaps for exposure, but propagate load only
    // along the nearest edges. Coordinates are eighths of a tile.
    void init() {
        for (int i = 0; i < n; i++) {
            auto& t = slot[i];
            Mask inherited{};
            t.blockers.each([&](int j) {
                auto& h = slot[j];
                inherited |= h.ancestors;
                h.under.set(i);
                for (int k = 0; k < 4; k++) {
                    if (std::abs(h.x - t.x - (k & 1 ? 2 : -2)) < 4 &&
                        std::abs(h.y - t.y - (k & 2 ? 2 : -2)) < 4)
                        t.covers[k].set(j);
                }
            });
            t.ancestors = inherited;
            t.ancestors |= t.blockers;
            t.blockers.each([&](int j) {
                if (!inherited.test(j)) {
                    t.parents.set(j);
                    slot[j].children.set(i);
                }
            });
            t.ancestors.each([&](int j) { slot[j].below.set(i); });
            t.depth = t.ancestors.count();
            t.single = t.word = -1;
            for (int j = 0; j < W; j++) {
                if (!t.parents.x[j]) continue;
                if (t.word >= 0) {
                    t.word = -1;
                    break;
                }
                t.word = j;
            }
            if (t.word >= 0 && pop(t.parents.x[t.word]) == 1)
                t.single = t.word * 64 + firstBit(t.parents.x[t.word]);
        }
        for (int i = n - 1; i >= 0; i--) {
            auto& t = slot[i];
            t.span = t.depth;
            t.height = 0;
            t.children.each([&](int j) {
                t.span = std::max(t.span, slot[j].span);
                t.height = std::max(t.height, slot[j].height + 1);
            });
            t.work = t.below.count();
            t.root = std::sqrt(float(t.work));
        }
    }
    bool visible(const Slot& s, const Mask& live) const {
        if (s.blind) return false;
        for (const Mask& m : s.covers)
            if (!(m & live).any()) return true;
        return false;
    }
};

enum Item { REVIVE = -101, MOVE = -102, UNDO = -103, SHUFFLE = -104, STOP = -105 };
struct Items {
    bool revive, move, undo, shuffle;
};
struct Tray {
    int n;
    u8 count[K], face[7];
    // A second copy is inserted next to its mate. The transfer order matters.
    bool push(int f) {
        if (count[f] == 2) {
            count[f] = 0;
            int k = 0;
            for (int i = 0; i < n; i++)
                if (face[i] != f) face[k++] = face[i];
            n = k;
            return true;
        }
        if (count[f]++) {
            int i = n++;
            while (i > 0 && face[i - 1] != f) {
                face[i] = face[i - 1];
                --i;
            }
            face[i] = f;
        } else
            face[n++] = f;
        return false;
    }
    void park() {
        for (int i = 0; i < 3; i++) count[face[i]]--;
        n -= 3;
        for (int i = 0; i < n; i++) face[i] = face[i + 3];
    }
};

enum Mode { Ordinary, Color, Lightning };
struct Public {
    const Layout* g;
    Mask live, known, ready, color;
    Tray tray;
    Items items;
    int mode, active, undo, lastUndo, undoFace;
    u8 face[R], used[K], colors[K], reserve[3];
    int collected, expired;
    int goal = 10; // Legacy requests omit the target.
    u8 tick[S];
    u32 shown;
    int needed() const { return goal - collected; }
    bool paid() const { return mode == Lightning && needed() <= 0; }
    bool early() const { return mode == Lightning && needed() > 0; }
    int expiry() const {
        int t = 5;
        ready.each([&](int i) {
            if (tick[i]) t = std::min(t, int(tick[i]));
        });
        return t;
    }
    int handColumn(int i) const { return (i - S) / 2; }
    int top(int col) const { return S + 2 * col + reserve[col] - 1; }
};
} // namespace tiles::mapped
