#pragma once
#include "interlocked.hpp"
#include "tray_search.hpp"
#include <memory>
#include <new>

namespace tiles::mapped {
// The view adapter supplies geometry, optional layout constraints and
// observations. No deal identifiers or random draws enter this interface.
struct Engine {
    static constexpr size_t header = 64;
    static constexpr size_t maxWords = 1 + 4 * S + S * (S - 1) / 2 + 3 + 2 * 16 + S;
    Layout layout;
    std::vector<int32_t> signature;
    Solver solver;
    // Keep the additional workspace per advisor, allocating it only
    // for layouts that actually need the extra comparisons.
    std::unique_ptr<interlocked::Search> pressure;
    std::unique_ptr<alternatives::Review> alternativesReview;

    bool prepare(const int32_t* map, size_t n) {
        if (!map || n < 5 || n > maxWords || map[0] > S || map[0] < 6) return false;
        if (n == signature.size() &&
            (map == signature.data() || !std::memcmp(signature.data(), map, n * sizeof(*map))))
            return true;
        signature.clear();
        std::memset(&layout, 0, sizeof(layout));
        layout.n = map[0];
        size_t j = 1;
        for (int i = 0; i < layout.n; i++) {
            if (j + 4 > n) return false;
            auto& slot = layout.slot[i];
            slot.x = map[j++];
            slot.y = map[j++];
            if (slot.x < -4096 || slot.x > 4096 || slot.y < -4096 || slot.y > 4096) return false;
            slot.blind = map[j++] != 0;
            int count = map[j++];
            if (count < 0 || count > i || j + count > n) return false;
            for (int k = 0; k < count; k++) {
                int parent = map[j++];
                if (parent < 0 || parent >= i || slot.blockers.test(parent)) return false;
                slot.blockers.set(parent);
            }
        }
        if (j != n && !layout.supply.read(map + j, n - j, layout.n)) return false;
        layout.init();
        alternativesReview.reset();
        signature.assign(map, map + n);
        return true;
    }

    bool decode(const int32_t* m, size_t n, Public& p) const {
        if (!m || n != header + R || signature.empty()) return false;
        p.g = &layout;
        p.mode = m[0];
        p.shown = u32(m[58]) & 0x1fffeu;
        p.active = m[1];
        // Word 63 was zero in the original ten-bolt protocol. Keep the
        // target independent of supply, which may be absent after a payout.
        if (m[63] && (p.mode != Lightning || m[63] < 1 || m[63] > S)) return false;
        p.goal = m[63] ? m[63] : 10;
        if (p.mode == Lightning && layout.supply.gold && p.goal > layout.supply.gold) return false;
        p.collected = m[3] ? p.goal : m[57];
        if (p.collected < 0 || p.collected > p.goal || (p.mode != Lightning && p.collected != 0)) return false;
        if (p.early() && m[61] >= 0 && m[61] <= layout.supply.gold - p.collected) p.expired = m[61];
        if (p.mode < Ordinary || p.mode > Lightning || p.paid() != (m[3] != 0)) return false;
        if (p.active > layout.n || p.active <= 0 || p.active % 3 || m[5] < 0 || m[5] >= 7) return false;
        p.items = {!!(m[4] & 1), !!(m[4] & 2), !!(m[4] & 4), !!(m[4] & 8)};
        for (int i = 0; i < m[5]; i++) {
            int f = m[10 + i];
            if (f < 1 || f >= K || p.tray.push(f)) return false;
        }
        p.undo = m[7];
        p.lastUndo = m[8];
        p.undoFace = m[17];
        if (p.undo < -1 || p.undo >= R || p.lastUndo < -1 || p.lastUndo >= R || p.undoFace < 0 ||
            p.undoFace >= K)
            return false;
        for (int k = 0; k < K; k++) {
            int used = m[18 + k], taken = m[36 + k];
            if (used < 0 || used > 255 || used % 3 || taken < 0 || taken > 3) return false;
            p.used[k] = u8(used);
            p.colors[k] = u8(taken);
        }
        int reserve = 0;
        for (int j = 0; j < 3; j++) {
            if (m[54 + j] < 0 || m[54 + j] > 2) return false;
            p.reserve[j] = u8(m[54 + j]);
            reserve += p.reserve[j];
            for (int k = 0; k < p.reserve[j]; k++) {
                int i = S + 2 * j + k;
                int f = m[header + i] & 31;
                if (!f || f >= K) return false;
                p.face[i] = u8(f);
            }
        }
        for (int i = 0; i < layout.n; i++) {
            int flags = m[header + i];
            if (!(flags & 256)) continue;
            p.live.set(i);
            if (flags & 512) {
                if (p.mode != Color) return false;
                p.color.set(i);
            }
            int f = flags & 31;
            if (f >= K) return false;
            if (flags & 1024) {
                if (!f) return false;
                if (p.early() && f == 17) {
                    const int timer = (flags >> 12) & 7;
                    if (timer > 4) return false;
                    p.tick[i] = u8(timer);
                }
                p.ready.set(i);
            }
            if (f) {
                p.known.set(i);
                p.face[i] = u8(f);
            }
        }
        if (!p.ready.any() || p.ready.count() > 57 || p.known.count() > 120) return false;
        const int board = p.active - reserve - p.tray.n;
        if (p.known.count() >= board) return false;
        if (!p.paid() && p.live.count() != board) return false;
        if (!p.paid()) {
            bool valid = true;
            p.live.each([&](int i) {
                if (p.ready.test(i) == (layout.slot[i].blockers & p.live).any()) valid = false;
            });
            if (!valid) return false;
        }
        if (p.paid()) {
            // A complete pre-reward template gives an upper bound. Remove
            // unseen occurrences that would already have to be visible.
            for (int i = 0; i < layout.n; i++) {
                if (p.live.test(i) && !p.known.test(i) && !(layout.slot[i].blockers & p.live).any())
                    p.live.clear(i);
            }
            if (p.live.count() < board) return false;
        }
        if (p.undo >= 0) {
            if (!p.undoFace || !p.tray.count[p.undoFace]) return false;
            if (p.undo < S) {
                if (p.undo >= layout.n || p.live.test(p.undo)) return false;
            } else if (p.top(p.handColumn(p.undo)) + 1 != p.undo)
                return false;
        }
        return true;
    }

    // Symbol numbers belong to the local recognizer. A change of number
    // should not change how the same samples are dealt. Keep lightning
    // separate. Order other symbols by their first current occurrence,
    // then by the counters still relevant to unseen copies.
    static void relabel(Public& p) {
        u8 ids[K]{};
        ids[17] = 17;
        u8 next = 1;
        auto remember = [&](int f) {
            if (f && !ids[f]) ids[f] = next++;
        };
        for (int i = 0; i < p.tray.n; i++) remember(p.tray.face[i]);
        for (int f : p.face) remember(f);
        int rest[16], n = 0;
        for (int f = 1; f <= 16; f++)
            if (!ids[f]) rest[n++] = f;
        std::sort(rest, rest + n, [&](int a, int b) {
            if (((p.shown >> a) & 1) != ((p.shown >> b) & 1)) return (p.shown & (1u << a)) != 0;
            return p.used[a] != p.used[b] ? p.used[a] > p.used[b] : p.colors[a] > p.colors[b];
        });
        for (int i = 0; i < n; i++) remember(rest[i]);
        const auto old = p.tray;
        p.tray = {};
        for (int i = 0; i < old.n; i++) p.tray.push(ids[old.face[i]]);
        for (auto& f : p.face) f = ids[f];
        p.undoFace = ids[p.undoFace];
        auto permute = [&](u8(&counts)[K]) {
            u8 before[K];
            std::copy(counts, counts + K, before);
            for (int i = 1; i < K; i++) counts[ids[i]] = before[i];
        };
        permute(p.colors);
        permute(p.used);
        u32 known = p.shown;
        p.shown = 0;
        for (int i = 1; i <= 16; ++i)
            if ((known >> i) & 1) p.shown |= 1u << ids[i];
    }

    static bool selectable(const Public& p, int i) {
        return i >= 0 && i < R && p.face[i] && (i < S ? p.ready.test(i) : p.top(p.handColumn(i)) == i);
    }

    int recommend(const int32_t* map, size_t size, const int32_t* state, size_t count,
                  ReviewScores* report = nullptr) {
        if (report) report->clear();
        if (!prepare(map, size)) return -1;
        Public p{};
        if (!decode(state, count, p)) return -1;
        // Word 59 selects regular (0), paired piles (1), a separate
        // last-transfer review (2), a dominant pile (3) or four towers
        // sharing their top cards in two pairs (4). A separate pass (5)
        // compares ways out of a crowded tray.
        const bool paired = state[59] == 1;
        const bool lastMove = state[59] == 2;
        const bool crowded = state[59] == 5;
        const bool pairedCover = state[59] == 4;
        const bool branches = (state[59] == 3 || pairedCover) && state[6] >= 0;
        if (lastMove && !interlocked::Search::lastMoveApplies(p)) return -1;
        if (crowded && !alternatives::Review::applies(p)) return -1;
        const bool compare = crowded || lastMove || interlocked::Search::applies(p, paired);
        const bool allowBeforeRevive = compare || Solver::timedPressure(p) || Solver::reviewClock(p);
        auto canUse = [&](int a) { return Solver::legalItem(p, a, allowBeforeRevive); };
        if (!canUse(state[6]) && !selectable(p, state[6])) return -1;
        relabel(p);
        int a;
        PileOpening::Branches groups;
        if (crowded) {
            if (!alternativesReview)
                alternativesReview.reset(new (std::nothrow) alternatives::Review(layout));
            if (!alternativesReview) return -1;
            // Word 62 selects the tray comparison for this pile structure.
            a = alternativesReview->recommend(p, state[6], state[62] == 1, state[62] == 2);
        } else if (PileOpening::applies(p, paired, branches) &&
            (!branches || groups.read(layout, state + header, pairedCover))) {
            auto options = base(p);
            if (branches) options.branches = &groups;
            options.style = Options::Style::Opening;
            options.width = PileOpening::width;
            options.steps = PileOpening::horizon;
            options.transfer = false;
            // The opening can replace a tile recommendation. Spending an
            // item remains the responsibility of the regular policy.
            a = solver.check.player.review(p, options, report);
            if (a < 0) {
                if (report) report->clear();
                a = state[6];
            }
        } else if (compare) {
            if (!pressure) pressure.reset(new (std::nothrow) interlocked::Search());
            // Word 60 only limits work inside an already eligible comparison.
            const bool compact = paired && state[60] == 1;
            a = pressure ? pressure->recommend(p, state[6], solver, lastMove, report, compact)
                         : solver.decide(p, state[6], report);
        } else {
            a = solver.decide(p, state[6], report);
        }
        if (canUse(a)) return a;
        if (!selectable(p, a) || a == p.lastUndo) return -1;
        if (p.tray.n == 6 && !p.items.revive && p.tray.count[p.face[a]] < 2) return -1;
        return a;
    }
};
} // namespace tiles::mapped
