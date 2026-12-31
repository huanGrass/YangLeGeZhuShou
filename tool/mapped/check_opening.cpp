// Synthetic layouts and observations. No template or gameplay data required.
#include "../../native/mapped/engine.hpp"
#include <array>
#include <iostream>
#include <memory>
#include <stdexcept>

using namespace tiles::mapped;

namespace {
using State = std::array<int32_t, Engine::header + R>;

void check(bool condition, const char* why) {
    if (!condition) throw std::runtime_error(why);
}

// Two interlocked piles or a wider pile and two smaller ones. Add every
// overlapping earlier occurrence, including transitive blockers.
std::vector<int32_t> geometry(bool rotate = false, bool branches = false) {
    std::vector<int32_t> map{branches ? 276 : 210};
    std::vector<std::pair<int, int>> slots;
    for (int layer = 0; layer < (branches ? 24 : 42); ++layer) {
        for (int y = 0; y <= (branches ? 80 : 40); y += 40) {
            for (int x = 4 * (layer % 2); x <= (branches && y == 0 ? 48 : 16); x += 8) {
                map.insert(map.end(), {rotate ? y : x, rotate ? x : y, 0, 0});
                auto count = map.size() - 1;
                for (int i = 0; i < int(slots.size()); ++i) {
                    if (slots[i].second != y || std::abs(slots[i].first - x) >= 8) continue;
                    map.push_back(i);
                    ++map[count];
                }
                slots.emplace_back(x, y);
            }
        }
    }
    check(slots.size() == size_t(map.front()), "bad test layout");
    return map;
}

State view(const Layout& g, int active, int held, int shift) {
    State m{};
    m[1] = active;
    m[4] = 15;
    m[5] = held;
    m[6] = m[7] = m[8] = -1;
    m[59] = 1;
    auto face = [=](int i) { return 1 + ((i + shift) % 15); };
    for (int i = 0; i < held; ++i) m[10 + i] = face(i / 2);
    int removed = g.n - active + held;
    for (int i = 0; i < (g.n - active) / 3; ++i) m[18 + face(i)] += 3;
    Mask live{};
    for (int i = removed; i < g.n; ++i) live.set(i);
    live.each([&](int i) {
        const auto& slot = g.slot[i];
        auto& q = m[Engine::header + i];
        q = 256;
        if (!(slot.blockers & live).any()) {
            q |= 1024 | face((i - removed) / 2);
            if (m[6] < 0) m[6] = i;
        } else if (g.visible(slot, live))
            q |= face((i - removed) / 2);
    });
    return m;
}

void checkBranches() {
    const auto map = geometry(false, true), rotated = geometry(true, true);
    auto engine = std::make_unique<Engine>();
    check(engine->prepare(map.data(), map.size()), "branch template");
    const auto& g = engine->layout;
    const auto large = 1 << 16, small = 1 << 17;
    auto make = [&](int left, int held, int shift) {
        auto m = view(g, left, held, shift);
        m[59] = 3;
        for (int i = 0; i < g.n; ++i) {
            auto& t = g.slot[i];
            if (t.height >= 4 && t.height <= 20) m[Engine::header + i] |= t.y ? small : large;
        }
        return m;
    };
    auto recommend = [&](const State& m, ReviewScores* report = nullptr) {
        return engine->recommend(map.data(), map.size(), m.data(), m.size(), report);
    };
    auto first = make(276, 0, 0);
    PileOpening::Branches groups;
    check(groups.read(g, first.data() + Engine::header), "branch markers");
    check(groups.difference(g.slot[0], 0) == 1 && groups.difference(g.slot[7], 7) == -1,
          "opposite covers");
    Slot bridge{};
    groups.main.each([&](int i) {
        if (bridge.below.count() < 2) bridge.below.set(i);
    });
    groups.sides.each([&](int i) {
        if (bridge.below.count() == 2) bridge.below.set(i);
    });
    check(groups.difference(bridge, 0) == 1.f / 3, "shared cover");
    check(groups.difference(g.slot[g.n - 1], g.n - 1) == 0, "unrelated leaf");
    auto malformed = first;
    malformed[Engine::header] |= large | small;
    check(!groups.read(g, malformed.data() + Engine::header), "conflicting group markers");
    check(!groups.read(g, first.data() + Engine::header, true), "unequal paired covers");
    std::array<int32_t, S> equal{};
    std::fill_n(equal.begin(), 40, large);
    std::fill_n(equal.begin() + 40, 40, small);
    check(!groups.read(g, equal.data()), "equal groups cannot use the dominant-pile rule");
    check(groups.read(g, equal.data(), true), "two equal pairs");
    equal[0] |= small;
    check(!groups.read(g, equal.data(), true), "paired cover conflict");
    equal[0] = equal[40] = 0;
    check(!groups.read(g, equal.data(), true), "paired cover needs two substantial cores");
    Public early{};
    early.mode = Ordinary;
    early.active = 294;
    early.items.revive = true;
    check(PileOpening::applies(early, false, true) && !PileOpening::applies(early, true),
          "large layout opening");
    early.items.revive = false;
    early.items.move = true;
    early.active = 276;
    early.tray.n = 5;
    check(PileOpening::applies(early, false, true) && !PileOpening::applies(early, true),
          "only branches can rely on move without revive");
    early.tray.n = 6;
    check(!PileOpening::applies(early, false, true), "move cannot rescue a full tray");
    early.tray.n = 5;
    early.items.move = false;
    check(!PileOpening::applies(early, false, true), "no transfer left");
    early.items.move = true;
    early.mode = Lightning;
    check(!PileOpening::applies(early, false, true), "branches on special board");
    early.items.revive = true;
    check(!PileOpening::applies(early, false, true), "revive on special board");
    bool changed = false, grouped = false;
    for (int left : {276, 243, 195, 168}) {
        for (int held : {0, 2, 5, 6}) {
            auto state = make(left, held, 0);
            const auto before = state;
            ReviewScores scores;
            const int a = recommend(state, &scores);
            check(a >= 0 && a < g.n && (state[Engine::header + a] & 1024), "branch recommendation");
            check(std::isfinite(scores.values[a]), "branch score");
            check(scores.prefix[0] == -1 || scores.prefix[0] == a, "prefix starts on another pick");
            Mask used{};
            bool ended = false;
            for (int i : scores.prefix) {
                if (i == -1) {
                    ended = true;
                    continue;
                }
                check(!ended && i >= 0 && i < g.n && (state[Engine::header + i] & 1024) &&
                          !g.slot[i].blind && !used.test(i),
                      "unavailable tile in prefix");
                used.set(i);
            }
            grouped |= used.count() >= 2;
            check(state == before && a == recommend(make(left, held, 7)), "branch symbol permutation");
            check(a == engine->recommend(rotated.data(), rotated.size(), state.data(), state.size()),
                  "rotated branches");
            check(a == recommend(state), "restored branch template");
            state[59] = 0;
            const int ordinary = recommend(state, &scores);
            for (int i : scores.prefix) check(i == -1, "stale opening prefix");
            changed |= ordinary != a;
            state = view(g, left, held, 0);
            state[59] = 3;
            check(recommend(state) == ordinary, "missing branch markers");
            state = before;
            state[8] = a;
            check(recommend(state) != a, "branch undo");
        }
    }
    check(changed, "branch plan not exercised");
    check(grouped, "no visible opening route");
    for (int left : {276, 165, 93}) {
        auto state = make(left, 2, 0);
        if (left > 165) {
            const int withRevive = recommend(state);
            state[4] &= ~1;
            check(recommend(state) == withRevive, "move keeps branch opening available");
            state[4] &= ~2;
        }
        int a = recommend(state);
        state[59] = 0;
        check(a == recommend(state), "outside branch opening");
    }
}

void exposures() {
    auto g = std::make_unique<Layout>();
    g->n = 5;
    g->slot[1].x = 8;
    g->slot[2].x = 4;
    g->slot[2].blockers.set(0);
    g->slot[2].blockers.set(1);
    g->slot[3].blockers.set(0);
    g->slot[4].x = 4;
    g->slot[4].blind = true;
    g->slot[4].blockers = g->slot[2].blockers;
    g->init();
    Public p{};
    p.g = g.get();
    for (int i = 0; i < g->n; ++i) p.live.set(i);
    for (int i : {0, 1}) {
        p.ready.set(i);
        p.known.set(i);
    }
    auto first = PileOpening::exposes(p, 0);
    check(first.selectable == 1 && first.corner == 1, "exposure count");
    p.known.set(2);
    check(!PileOpening::exposes(p, 0).corner, "previously seen corner");
    p.live.clear(1);
    check(PileOpening::exposes(p, 0).selectable == 2, "final blocker");
}
// No known triple fits, but each top can still be tried with a revive.
// The hidden positions carry only a presence flag.
State jam(const Layout& g, int held, int shift, int items) {
    auto m = view(g, 120, held, shift);
    m[4] = items;
    int j = 0;
    for (int i = 0; i < g.n; ++i) {
        auto& slot = m[Engine::header + i];
        slot &= ~31;
        if (slot & 1024) slot |= 1 + (6 + shift + j++) % 15;
    }
    m[7] = g.n - m[1] + held - 1;
    m[17] = m[10 + held - 1];
    return m;
}

// Straight enumeration is inexpensive with at most three spaces left.
// Use physical blockers and the reserve stacks, independent of the planner's masks.
bool reachesClear(Public p, int site) {
    if (p.tray.push(p.face[site])) return true;
    if (p.tray.n == 7) return false;
    if (site < S) {
        p.live.clear(site);
        p.known.clear(site);
    } else {
        --p.reserve[p.handColumn(site)];
    }
    for (int i = 0; i < p.g->n; ++i) {
        if (p.known.test(i) && !(p.live & p.g->slot[i].blockers).any() && reachesClear(p, i)) return true;
    }
    for (int col = 0; col < 3; ++col)
        if (p.reserve[col] && reachesClear(p, p.top(col))) return true;
    return false;
}

void checkVisibleRoutes() {
    auto e = std::make_unique<Engine>();
    auto g = geometry();
    check(e->prepare(g.data(), g.size()), "test visibility layout");
    auto v = std::make_unique<interlocked::VisiblePlan>();
    interlocked::RevealEffect effect;
    int possible = 0, impossible = 0;
    for (int held : {4, 5, 6}) {
        for (int sample = 0; sample < 36; ++sample) {
            auto m = view(e->layout, 120, held, 0);
            Public p{};
            check(e->decode(m.data(), m.size(), p), "view for enumeration");
            // Vary the number of known non-top faces and the order of parked cards.
            p.live.each([&](int i) {
                if (!p.ready.test(i) && (e->layout.slot[i].blockers & p.live).count() <= 3 &&
                    (i + sample) % 3)
                    p.known.set(i);
                if (p.known.test(i)) p.face[i] = u8(1 + (i * 7 + sample * 3) % (4 + sample % 12));
            });
            const int rows = sample % 3;
            p.active += 3 * rows;
            for (int c = 0; c < 3; ++c) {
                p.reserve[c] = u8(rows);
                for (int k = 0; k < rows; ++k) p.face[S + c * 2 + k] = u8(1 + (sample + c * 2 + k) % 8);
            }
            check(v->init(p), "visible subset");
            const u64 legal = v->legal(v->hand, 7 - held);
            for (int i = 0; i < v->r; ++i) {
                const int a = v->t[i].i;
                const bool clear = reachesClear(p, a);
                check(clear == bool(legal & v->bit(i)), "visible triple before filling the tray");
                if (clear)
                    ++possible;
                else
                    ++impossible;
            }

            if (legal && v->options(p)) {
                for (int i = 0; i < v->size; ++i) {
                    const int action = v->outcome(i);
                    check(action >= 0 && reachesClear(p, action), "keep a reachable triple");
                }
            }
            // A particular face may be lucky. Averaged over the specified
            // hypothetical pool, the reveal adjustment must be zero.
            int i = v->t[0].i;
            check(i < S, "board sample");
            auto before = p.known;
            before.clear(i);
            int pool[K]{};
            const int unseen = p.active - held - 3 * rows - before.count();
            for (int j = 0; j < unseen; ++j) ++pool[1 + ((j * 7 + sample) % 15)];
            double bias = 0;
            for (int f = 1; f <= 15; ++f)
                if (pool[f]) {
                    p.face[i] = u8(f);
                    auto delta = effect.luck(p, before, i, pool);
                    check(std::isfinite(delta) && effect.total == unseen, "bounded correction");
                    bias += pool[f] * delta;
                }
            check(unseen > 0 && std::abs(bias / unseen) < 1e-6, "centered reveal adjustment");
        }
    }
    check(possible > 0 && impossible > 0, "both clear and blocked cases");
}

// Equal tray counts are not sufficient for the position features.
// Distinguish histories irrespective of which items are still available.
void cacheIdentity() {
    using interlocked::Search;
    Public p{};
    for (int face : {1, 2, 3, 4}) p.tray.push(face);
    p.active = 36;
    p.undo = p.lastUndo = -1;
    const auto initial = Search::positionKey(p);
    auto other = p;
    std::swap(other.tray.face[0], other.tray.face[3]);
    check(quickHash(p) == quickHash(other), "base planner ignores unused tray order");
    check(Search::positionKey(other) != initial, "distinguish the first three positions");
    for (int face : {1, 8, 9, 16}) {
        auto cleared = p;
        cleared.used[face] = 3;
        check(Search::positionKey(cleared) != initial, "count previously removed sets");
    }
    for (bool available : {false, true}) {
        auto prior = p;
        prior.items.undo = available;
        const auto key = Search::positionKey(prior);
        prior.undo = 1;
        prior.undoFace = 4;
        check(Search::positionKey(prior) != key, "distinguish the last take");
    }
    check(initial == Search::positionKey(p), "stable without a move");
}

// Exercise the explicit unsupported-state path after a valid position,
// including a completely blocked tray and a large set of visible corners.
void encoderFallback() {
    auto engine = std::make_unique<Engine>();
    auto map = geometry();
    check(engine->prepare(map.data(), map.size()), "fallback template");
    auto symbols = std::make_unique<interlocked::Symbols>();
    interlocked::Input input{};
    auto position = [&](int held, int items) {
        auto m = jam(engine->layout, held, 0, items);
        Public p{};
        check(engine->decode(m.data(), m.size(), p), "fallback position");
        return p;
    };
    auto good = position(4, 15);
    // The rank and outcome networks both append their own fields after
    // the 96 common inputs. Writing the summary must leave those intact.
    Frontier features{};
    check(features.init(good), "ordinary feature inputs");
    std::array<float, G + 4> context{};
    constexpr float untouched = -12345.f;
    context.fill(untouched);
    features.summary(good, context.data());
    check(std::none_of(context.begin(), context.begin() + G, [](float x) { return x == untouched; }),
          "all shared features initialized");
    check(std::all_of(context.begin() + G, context.end(), [](float x) { return x == untouched; }),
          "shared features end before model-specific inputs");
    check(symbols->encode(good, input), "position can be evaluated");
    auto blocked = position(6, 0);
    check(!symbols->encode(blocked, input), "no available tile or item");
    auto large = good;
    large.live.each([&](int j) {
        if (!large.known.test(j) && large.known.count() < 63) {
            large.face[j] = 1;
            large.known.set(j);
        }
    });
    check(large.known.count() == 63 && !symbols->encode(large, input), "too many visible tiles");
    check(symbols->encode(good, input), "supported again after fallback");
}

void beamCandidates() {
    auto beam = std::make_unique<Beam>();
    Public p{};
    p.lastUndo = -1;
    for (int f : {1, 1, 2, 3, 4}) p.tray.push(f);
    Desk d{};
    d.one = (1u << 2) | (1u << 3) | (1u << 4);
    d.two = 1u << 1;
    auto add = [&](int f, bool leaf, bool stored = false) {
        const int i = d.n++;
        auto& t = d.t[i];
        t.site = i;
        t.f = f;
        t.bit = 1u << f;
        t.leaf = leaf;
        t.stored = stored;
        t.ready = true;
        d.top.add(i);
        d.solo |= t.bit;
        if (++d.free[f] == 2) d.duo |= t.bit;
        ++d.r;
    };
    add(1, true);
    add(1, true);
    add(1, true, true);
    add(2, true);
    add(2, true);
    add(3, true);
    add(5, true);
    add(6, false);
    Options opt{};
    opt.steps = 1;
    Pick pick;
    auto visited = [&](int j) { return pick.best[j] > -1e19f; };
    beam->search(d, p, opt, pick);
    check(visited(0) && !visited(1) && visited(2), "separate reserve and board copies");
    check(visited(3) && !visited(4) && !visited(5), "single requires two free copies");
    check(!visited(6) && visited(7), "unmatched leaf and advancing tile");
    p.lastUndo = 0;
    opt.forced = 6;
    beam->search<true>(d, p, opt, pick);
    check(pick.chosen == 6 && !visited(1), "explicit first pick can evaluate a leaf");
    p.tray.push(7);
    d.one |= 1u << 7;
    opt.transfer = true;
    beam->search<true>(d, p, opt, pick);
    check(pick.chosen == -1, "forced miss still respects the last slot");
    opt.forced = -1;
    beam->search(d, p, opt, pick);
    check(!visited(0) && visited(1) && !visited(3) && !visited(7), "undo and mandatory clear");
    p.items.revive = true;
    beam->search(d, p, opt, pick);
    check(visited(3) && visited(7), "transfer with a revive");
    opt.transfer = false;
    beam->search(d, p, opt, pick);
    check(!visited(3) && !visited(7), "no virtual slot without a transfer");
}

void pressureCheck() {
    using interlocked::Search;
    auto e = std::make_unique<Engine>();
    auto rotated = std::make_unique<Engine>();
    const auto normal = geometry(), horizontal = geometry(true);
    check(e->prepare(normal.data(), normal.size()), "pressure template");
    auto advise = [&](const State& m) {
        return e->recommend(normal.data(), normal.size(), m.data(), m.size());
    };
    auto m = jam(e->layout, 5, 0, 15);
    Public p{};
    check(e->decode(m.data(), m.size(), p), "blocked observation");
    check(Search::applies(p, true) && !Search::applies(p, false), "shape check");
    check(!Solver::legalItem(p, MOVE) && Solver::legalItem(p, MOVE, true), "early move permission");
    check(!Solver::legalItem(p, SHUFFLE) && Solver::legalItem(p, SHUFFLE, true),
          "early shuffle permission");
    check(!Solver::legalItem(p, REVIVE, true), "automatic revive reserved");
    check(Search::compareTiles(p) && Search::maySpend(p), "two midgame budgets");
    for (int n : {0, 3}) {
        p.tray.n = n;
        check(Search::applies(p, true) && !Search::maySpend(p), "early choice without items");
    }
    p.active = 75;
    for (int n : {0, 3, 7}) {
        p.tray.n = n;
        check(!Search::applies(p, true), "tray boundary");
    }
    p.tray.n = 5;
    for (int n : {18, 21, 165, 168}) {
        p.active = n;
        check(Search::applies(p, true) == (n == 21 || n == 165), "stage boundary");
    }
    p.active = 120;
    for (int mode : {Color, Lightning}) {
        p.mode = mode;
        check(!Search::applies(p, true), "mode boundary");
    }
    p.mode = Ordinary;
    p.active = 66;
    p.items = {false, false, true, false};
    check(Search::applies(p, true), "one usable undo");
    p.undo = -1;
    check(!Search::applies(p, true) && !Solver::legalItem(p, UNDO, true), "undo unavailable");

    p.items = {false, true, false, false};
    for (int mode : {Ordinary, Color, Lightning}) {
        p.mode = mode;
        for (int active : {18, 21, 90, 165, 168}) {
            p.active = active;
            for (int n : {2, 3, 4, 5, 6, 7}) {
                p.tray.n = n;
                check(Search::lastMoveApplies(p) ==
                          (mode == Ordinary && active >= 21 && active <= 165 && n >= 3 && n <= 6),
                      "last transfer boundaries");
            }
        }
    }
    auto extra = jam(e->layout, 3, 0, 2);
    extra[59] = 2;
    for (int items : {0, 1, 3, 4, 6, 8, 10}) {
        auto other = extra;
        other[4] = items;
        check(advise(other) == -1 && !e->pressure, "only the transfer may remain");
    }
    auto earlyMove = extra;
    earlyMove[6] = MOVE;
    check(advise(earlyMove) == -1 && !e->pressure, "three slots only compare tiles");

    for (int held : {4, 5, 6}) {
        m = jam(e->layout, held, 0, 15);
        auto ordinary = m;
        ordinary[59] = 0;
        const int standard = advise(ordinary);
        ordinary[60] = 1;
        check(advise(ordinary) == standard, "compact flag cannot enable a comparison");
        if (held == 4) check(!e->pressure, "no preview allocation on ordinary layouts");
        const auto before = m;
        int pick = advise(m);
        check(e->pressure && e->pressure->budget > 0, "no known escape must compare actions");
        check(m == before && advise(m) == pick, "repeatable without changing observations");
        check(pick == rotated->recommend(horizontal.data(), horizontal.size(), m.data(), m.size()),
              "swapped axes");
        check(pick == advise(jam(e->layout, held, 8, 15)), "renumbered symbols");
        check((pick >= 0 && pick < e->layout.n && (m[Engine::header + pick] & 1024)) || pick == MOVE ||
                  pick == UNDO || pick == SHUFFLE,
              "legal recommendation");
        auto compact = m;
        compact[60] = 1;
        const int quick = advise(compact);
        check(e->pressure->limits.draws == Search::compactLimits.draws &&
                  e->pressure->limits.batch == Search::compactLimits.batch,
              "pressureFast uses the compact comparison");
        check((quick >= 0 && quick < e->layout.n && (m[Engine::header + quick] & 1024)) ||
                  quick == MOVE || quick == UNDO || quick == SHUFFLE,
              "legal compact recommendation");
        ReviewScores report;
        check(e->recommend(normal.data(), normal.size(), compact.data(), compact.size(), &report) == quick,
              "compact scores must not affect the choice");
        auto renamed = jam(e->layout, held, 8, 15);
        renamed[60] = 1;
        check(quick == advise(renamed), "compact choice ignores symbol numbering");
        check(advise(m) == pick && e->pressure->limits.draws > Search::compactLimits.draws,
              "full comparison restored after compact decision");
        auto clear = view(e->layout, 69, held, 0);
        auto normalClear = clear;
        normalClear[59] = 0;
        check(advise(clear) == advise(normalClear), "certain clear keeps normal review");
        auto noTools = view(e->layout, 69, held, 0);
        noTools[4] = 0;
        int without = advise(noTools);
        noTools[59] = 0;
        check(without == advise(noTools), "no tools fallback");
    }
    auto late = view(e->layout, 81, 3, 0);
    late[4] = 2;
    late[59] = 2;
    auto last = std::make_unique<Engine>();
    const int choice = last->recommend(normal.data(), normal.size(), late.data(), late.size());
    check(last->pressure && choice != MOVE, "last transfer compares below 96 cards");
    check(choice == advise(late), "last transfer independent of previous review");
    late[60] = 1;
    check(choice == advise(late), "last transfer ignores compact flag");
    // Above 93 remaining cards we also compare two or three tile choices.
    // At 93 and below an uncrowded tray returns to the standard adviser.
    for (int active : {21, 90, 93, 96, 132, 165}) {
        for (int held : {0, 2, 3}) {
            auto v = view(e->layout, active, held, 0);
            Public current{};
            check(e->decode(v.data(), v.size(), current), "tile comparison observation");
            check(Search::applies(current, true) == (active > 93), "start and stop of tile review");
            check(!Search::maySpend(current), "no item override without pressure");
            int a = advise(v);
            check(a >= 0 && (v[Engine::header + a] & 1024), "visible tile in middle game");
            check(a == advise(v), "repeat middle game");
            check(a == advise(view(e->layout, active, held, 8)), "arbitrary symbol order");
            check(a == rotated->recommend(horizontal.data(), horizontal.size(), v.data(), v.size()),
                  "middle game axes");
            v[6] = UNDO;
            check(advise(v) == -1, "cannot accept an unavailable item suggestion");
        }
    }
    // Without a revive, the final open slot cannot be filled by a miss.
    // If the original hint is an item, no spent or unavailable item can replace it.
    for (int bit : {2, 4, 8}) {
        auto one = jam(e->layout, 6, 0, bit);
        one[6] = bit == 2 ? MOVE : bit == 4 ? UNDO : SHUFFLE;
        check(advise(one) == one[6], "only remaining item");
        one[60] = 1;
        check(advise(one) == one[6], "compact comparison respects the last slot");
        one[4] = 0;
        check(advise(one) == -1, "spent item");
        one[60] = 0;
        check(advise(one) == -1, "spent item in full comparison");
    }
    auto full = jam(e->layout, 6, 0, 8);
    check(advise(full) < 0, "no forced miss without revive");
}

} // namespace

int main() {
    exposures();
    checkBranches();
    checkVisibleRoutes();
    cacheIdentity();
    encoderFallback();
    beamCandidates();
    pressureCheck();
    auto engine = std::make_unique<Engine>();
    auto map = geometry();
    check(engine->prepare(map.data(), map.size()), "template");
    const auto& g = engine->layout;
    Public p{};
    auto first = view(g, g.n, 0, 0);
    check(engine->decode(first.data(), first.size(), p), "decode");
    PileOpening opening;
    opening.inspect(p);
    check(opening.load[0] > 0 && opening.load[0] == opening.load[1], "balanced opening");
    p.live.clear(0);
    opening.inspect(p);
    check(opening.difference(g.slot[1]) < 0 && opening.difference(g.slot[3]) > 0, "opposite pile");
    check(opening.vertical, "vertical axis");
    auto rotated = geometry(true);
    auto sideways = std::make_unique<Engine>();
    check(sideways->prepare(rotated.data(), rotated.size()), "rotated template");
    Public horizontal{};
    check(sideways->decode(first.data(), first.size(), horizontal), "rotated decode");
    horizontal.live.clear(0);
    PileOpening cross;
    cross.inspect(horizontal);
    check(!cross.vertical && cross.load[0] == opening.load[0] && cross.load[1] == opening.load[1],
          "horizontal split");
    check(!PileOpening::applies(p, false), "layout trigger");
    for (int mode : {Color, Lightning}) {
        p.mode = mode;
        check(!PileOpening::applies(p, true), "other mode");
    }
    p.mode = Ordinary;
    p.active = PileOpening::stop;
    check(!PileOpening::applies(p, true), "switch boundary");
    p.active += 3;
    check(PileOpening::applies(p, true), "last opening clear");
    p.items.revive = false;
    check(!PileOpening::applies(p, true), "revive spent");

    auto recommend = [&](const State& m) {
        return engine->recommend(map.data(), map.size(), m.data(), m.size());
    };
    bool changed = false;
    for (int left : {210, 195, 180, PileOpening::stop + 3}) {
        for (int held = 0; held < 7; ++held) {
            auto state = view(g, left, held, 0);
            auto before = state;
            int a = recommend(state);
            check(a >= 0 && a < g.n && (state[Engine::header + a] & 1024), "unplayable opening");
            ReviewScores scores;
            check(a == engine->recommend(map.data(), map.size(), state.data(), state.size(), &scores),
                  "requesting scores changed opening");
            check(std::isfinite(scores.values[a]), "missing opening score");
            for (int i = 0; i < R; ++i) {
                if (std::isnan(scores.values[i])) continue;
                check((state[Engine::header + i] & 1024) && scores.values[i] <= scores.values[a],
                      "opening score exposed a blocked or higher alternative");
            }
            check(state == before && a == recommend(state), "repeated view");
            check(sideways->recommend(rotated.data(), rotated.size(), state.data(), state.size()) == a,
                  "rotated decision");
            state[59] = 0;
            int standard = recommend(state);
            changed |= standard >= 0 && standard != a;
            state = before;
            state[6] = SHUFFLE;
            check(recommend(state) == -1, "premature item");
            state = before;
            check(a == recommend(view(g, left, held, 7)), "symbol permutation");
            state[8] = a;
            check(recommend(state) != a, "repeated undo");
            state = before;
            state[6] = g.n - 1;
            check(recommend(state) == -1, "covered proposal");
            state = before;
            state[7] = g.n - 1;
            check(recommend(state) == -1, "invalid undo target");
            state = before;
            state[5] = 7;
            check(engine->recommend(map.data(), map.size(), state.data(), state.size(), &scores) == -1,
                  "full tray");
            for (float v : scores.values) check(std::isnan(v), "stale opening score");
        }
    }
    check(changed, "opening flag must affect a decision");
    int a = recommend(first);
    first[59] = 0;
    check(recommend(first) >= 0, "ordinary fallback");
    first[59] = 1;
    check(recommend(first) == a, "cross-observation state");
    for (int left : {210, 93, 90, 18}) {
        auto normal = view(g, left, 2, 0);
        if (left > 165) normal[4] &= ~1; // revive already used
        int original = recommend(normal);
        normal[59] = 0;
        check(recommend(normal) == original, "outside both reviews");
    }
    std::cout << "Opening, item choice, public observation and legality checks passed.\n";
}
