#pragma once
#include "proposals.hpp"

namespace tiles::mapped {
// Count how many triples a sampled position allows without another item.
// Only the relative scores of real first picks leave this search. A path on
// a sample never qualifies as a guaranteed exit from the player's tray.
struct ChainSearch {
    static constexpr int capacity = 108, maxPicks = 10;
    struct Hand {
        u8 held[K];
        int size;
    };
    struct Entry {
        Bits taken;
        int clears;
        u32 generation;
    };
    Entry cache[1024]{};
    u32 generation = 0;
    int index[R], count, target, remaining;
    Bits prerequisites[capacity];
    u8 face[capacity];
    Hand initial;

    // A compact bit identifies a still-live occurrence, including each
    // reserve card. Compute the transitive closure in template order.
    bool build(const World& w, int goal) {
        const auto& p = w.p;
        if (p.active > capacity || p.tray.n > 6 || p.early() || p.color.count() > 1 ||
            p.live.count() + p.tray.n + p.reserve[0] + p.reserve[1] + p.reserve[2] != p.active)
            return false;
        if (++generation == 0) {
            std::fill(std::begin(cache), std::end(cache), Entry{});
            ++generation;
        }
        target = goal;
        count = 0;
        std::fill(index, index + R, -1);
        p.live.each([&](int i) {
            int j = index[i] = count++;
            face[j] = w.hidden[i];
            Bits path{};
            path.add(j);
            if (!p.ready.test(i))
                (p.g->slot[i].blockers & p.live).each([&](int k) {
                    path = path | prerequisites[index[k]];
                });
            prerequisites[j] = path;
        });
        for (int col = 0; col < 3; ++col) {
            Bits path{};
            for (int i = p.top(col); i >= S + 2 * col; --i) {
                int j = index[i] = count++;
                face[j] = p.face[i];
                path.add(j);
                prerequisites[j] = path;
            }
        }
        initial.size = p.tray.n;
        std::copy(p.tray.count, p.tray.count + K, initial.held);
        return true;
    }

    // Before the next clear, picks unrelated to that triple and its
    // blockers can be postponed. Enumerate sets of 1–3 missing copies,
    // taking their shared blockers only once. With static faces the set
    // already taken determines both the hand and the number of clears.
    int solve(const Hand& hand, Bits taken, int cleared) {
        if (cleared >= target) return target;
        u64 key = (taken.x * 0x5959d8c4931575f9ull) ^ (taken.y * 0x6871947685487abfull);
        auto& hit = cache[key >> 54];
        if (hit.generation == generation && hit.taken == taken) return hit.clears;
        if (--remaining < 0) return -1;
        const int room = 7 - hand.size;
        u8 members[K][capacity], lengths[K]{};
        u32 present = 0;
        for (int i = 0; i < count; ++i) {
            const int f = face[i];
            if (taken.has(i) || 3 - hand.held[f] > room) continue;
            const auto& need = prerequisites[i];
            if (pop(need.x & ~taken.x) + pop(need.y & ~taken.y) > room) continue;
            members[f][lengths[f]++] = u8(i);
            if (lengths[f] + hand.held[f] == 3) present |= 1u << f;
        }
        int best = cleared;
        auto take = [&](Bits path) {
            Bits added{path.x & ~taken.x, path.y & ~taken.y};
            if (added.count() > room) return false;
            int next = cleared;
            Hand after = hand;
            added.each([&](int i) {
                auto& held = after.held[face[i]];
                ++after.size;
                if (++held == 3) {
                    held = 0;
                    after.size -= 3;
                    ++next;
                }
            });
            assert(next > cleared && after.size >= 0 && after.size < 7);
            const int result = solve(after, taken | path, next);
            best = result < 0 ? -1 : std::max(best, result);
            return best < 0 || best == target;
        };
        for (int need = 1; need <= std::min(3, room); ++need) {
            for (u32 mask = present; mask; mask &= mask - 1) {
                const int f = firstBit(mask);
                if (3 - hand.held[f] != need) continue;
                const int n = lengths[f];
                const auto* ids = members[f];
                for (int a = 0; a <= n - need; ++a) {
                    const auto first = prerequisites[ids[a]];
                    if (need == 1) {
                        if (take(first)) return best;
                        continue;
                    }
                    for (int b = a + 1; b <= n - need + 1; ++b) {
                        const auto pair = first | prerequisites[ids[b]];
                        if (need == 2) {
                            if (take(pair)) return best;
                            continue;
                        }
                        for (int c = b + 1; c < n; ++c)
                            if (take(pair | prerequisites[ids[c]])) return best;
                    }
                }
            }
        }
        hit = {taken, best, generation};
        return best;
    }

    int trial(int site, int budget) {
        if (site < 0 || site >= R) return -1;
        const int i = index[site];
        if (i < 0 || prerequisites[i].count() != 1) return -1;
        Hand hand = initial;
        const int f = face[i];
        const bool clear = ++hand.held[f] == 3;
        if (clear) hand.held[f] = 0;
        hand.size += clear ? -2 : 1;
        if (hand.size >= 7) return 0;
        remaining = budget;
        return solve(hand, prerequisites[i], int(clear));
    }

    // The first suggestion is the reference on every draw. An exhausted
    // search budget contributes no advantage to either side.
    bool estimate(const Public& p, const Proposals& picks, int n, float (&delta)[maxPicks]) {
        if (p.early() || p.color.count() > 1 || p.active > capacity || p.items.move ||
            p.items.revive || p.tray.n < 3 || p.tray.n > 5 || (p.items.shuffle && p.active > 81))
            return false;
        Inventory law;
        if (!law.fit(p, true)) return false;
        Pattern pattern;
        const int goal = std::min(p.active / 3, p.items.shuffle ? 7 : p.items.undo ? 9 : 11);
        const int rounds = p.items.shuffle ? 52 : 96;
        double totals[maxPicks]{};
        Stream random{0x9e3779b97f4a7c15ull * 32255 + 0x3243f6a8885a308dull * u64(p.tray.n + p.active)};
        auto score = [&](int t) {
            return .22f * t / goal + .10f * (t >= 2) + .09f * (t >= 4) + .09f * (t >= 6) +
                   .50f * (t >= goal);
        };
        auto site = [&](int k) { return picks.planner.d.t[picks.proposal[k]].site; };
        int votes = 0;
        for (int i = 0; i < rounds; ++i) {
            World w{};
            if (!w.make(p, random, law, pattern) || !build(w, goal)) return false;
            int baseline = trial(site(0), 235);
            if (baseline < 0) continue;
            ++votes;
            for (int k = 1; k < n; ++k) {
                const int other = trial(site(k), 220);
                if (other >= 0) totals[k] += score(other) - score(baseline);
            }
        }
        if (votes * 4 < rounds * 3) return false;
        const float weight = .235f * (p.items.shuffle ? .50f : p.items.undo ? .85f : 1.05f);
        for (int k = 1; k < n; ++k) delta[k] = float(weight * totals[k] / votes);
        return true;
    }
};
} // namespace tiles::mapped
