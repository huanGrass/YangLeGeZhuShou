// Public observations only. No deck, cloud files or screenshot fixtures.
#include "../../native/mapped/engine.hpp"
#include <array>
#include <iostream>
#include <memory>
#include <stdexcept>

using namespace tiles::mapped;

namespace {
using Frame = std::array<int32_t, Engine::header + R>;
using alternatives::Review;

void check(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

// Stagger adjacent layers of a column so the next card can be partly seen.
std::vector<int32_t> columns(int n, int width) {
    std::vector<int32_t> map{n};
    for (int i = 0; i < n; ++i) {
        const int layer = i / width;
        map.insert(map.end(), {12 * (i % width), 3 * (layer % 2), 0, layer});
        for (int j = i % width; j < i; j += width) map.push_back(j);
    }
    return map;
}

Frame frame(int n, int width) {
    Frame state{};
    state[0] = Ordinary;
    state[1] = n;
    state[4] = 15;
    state[5] = 5;
    state[6] = 6;
    state[7] = 4;
    state[8] = -1;
    state[17] = 4;
    state[59] = 5;
    const int tray[] = {1, 1, 2, 3, 4};
    std::copy(std::begin(tray), std::end(tray), state.begin() + 10);
    for (int i = 5; i < n; i++) {
        state[Engine::header + i] = 256;
        if (i < 5 + width) state[Engine::header + i] |= 1024 | (5 + (i - 5) % 11);
    }
    return state;
}

// The screen reader can discover the same faces in a different order.
// Reverse the ordinary IDs, leaving lightning, flags and slot IDs alone.
Frame reversedPalette(const Frame& state) {
    Frame other = state;
    const auto rename = [](int f) { return f > 0 && f <= 16 ? 17 - f : f; };
    for (int i = 0; i < state[5]; ++i) other[10 + i] = rename(state[10 + i]);
    other[17] = rename(state[17]);
    other[58] = 0;
    for (int f = 1; f <= 16; ++f) {
        other[18 + rename(f)] = state[18 + f];
        other[36 + rename(f)] = state[36 + f];
        if (state[58] & (1 << f)) other[58] |= 1 << rename(f);
    }
    for (size_t i = Engine::header; i < state.size(); ++i)
        other[i] = (state[i] & ~31) | rename(state[i] & 31);
    return other;
}

void routes() {
    auto engine = std::make_unique<Engine>();
    const auto map = columns(60, 8);
    auto s = frame(60, 8);
    check(engine->prepare(map.data(), map.size()), "layout");
    auto review = std::make_unique<Review>(engine->layout);
    Public p{};
    check(engine->decode(s.data(), s.size(), p), "tray frame");
    check(Review::applies(p), "ordinary pressure");
    Review::Comparison trial;
    auto& options = trial.moves;
    const int n = review->propose(p, s[6], trial);
    check(n >= 2 && !trial.clear && options[0].action == s[6], "reference and alternatives");
    for (int i = 0; i < n; i++) {
        const int a = options[i].action;
        check(Engine::selectable(p, a) || Solver::legalItem(p, a, true), "illegal alternative");
    }
    p.lastUndo = options[0].action == 5 ? 7 : 5;
    const int fresh = review->propose(p, s[6], trial);
    for (int i = 0; i < fresh; i++) check(options[i].action != p.lastUndo, "repeated undo");
    p.lastUndo = -1;
    check(review->recommend(p, SHUFFLE) == SHUFFLE, "shuffle already selected");
    p.mode = Lightning;
    p.collected = 9;
    check(!Review::applies(p), "live timers must keep the lightning planner");
    p.collected = 0;
    p.mode = Ordinary;
    p.items = {};
    check(!review->propose(p, 6, trial) && !trial.clear, "pressure without items");
    p.items = {true, true, true, true};
    p.known.set(13);
    p.face[13] = 1;
    check(!review->propose(p, 5, trial) && trial.clear && review->scorer.c.need[1] == 2, "two-step clear");
    check(review->recommend(p, 5) == 5, "lost clear through a blocker");
    p.known.clear(13);
    p.face[13] = 0;
    p.known.set(21);
    p.face[21] = 1;
    check(review->propose(p, 6, trial) >= 2 && !trial.clear, "unknown blocker supplied a clear");
    p.face[21] = 17;
    check(!review->propose(p, 6, trial), "unexpected lightning symbol");
    p.known.clear(21);
    p.face[21] = 0;
    for (int i : {5, 7}) {
        p.live.clear(i);
        p.ready.clear(i);
        p.known.clear(i);
        p.face[i] = 0;
        p.ready.set(i + 8);
        p.known.set(i + 8);
        p.face[i + 8] = i;
    }
    p.reserve[0] = 2;
    p.face[S] = 1;
    p.face[S + 1] = 9;
    check(!review->propose(p, S + 1, trial) && trial.clear && review->scorer.c.need[1] == 2,
          "stored pair route");
    p.items = {};
    check(!Review::pressure(p) && Review::compareRoutes(p), "no items");
}

void clearChoice() {
    auto engine = std::make_unique<Engine>();
    const auto map = columns(60, 8);
    auto s = frame(60, 8);
    s[4] = 0;
    s[Engine::header + 5] = 256 | 1024 | 1;
    for (int i : {6, 7}) s[Engine::header + i] = 256 | 1024 | 2;
    Public p{};
    check(engine->prepare(map.data(), map.size()) && engine->decode(s.data(), s.size(), p), "clear frame");
    auto review = std::make_unique<Review>(engine->layout);
    Review::Comparison trial;
    review->propose(p, 6, trial);
    const auto& routes = review->scorer.c;
    const int original = routes.idx(6);
    check(trial.clear && original >= 0 && routes.need[1] == 1 && routes.need[2] == 2,
          "missing a visible route");
    auto& scores = review->scorer.o.logits;
    std::fill(std::begin(scores), std::end(scores), 0.f);
    scores[original] = 1;
    scores[routes.idx(8)] = 10;
    check(!review->otherRoute(p, original, trial.moves), "unrelated route or weak alternative");
    scores[routes.idx(7)] = 5;
    check(review->otherRoute(p, original, trial.moves) == 2 && trial.moves[1].action == 7,
          "same symbol at different positions");
    p.mode = Color;
    check(!review->otherRoute(p, original, trial.moves), "special same-face route");
    scores[routes.idx(5)] = 8;
    check(review->otherRoute(p, original, trial.moves) == 2 && trial.moves[0].action == 6 &&
              trial.moves[1].action == 5,
          "missing clear alternative");
    p.mode = Ordinary;
    check(review->otherRoute(p, original, trial.moves) == 3 && trial.moves[0].action == 6 &&
              trial.moves[1].action == 5 && trial.moves[2].action == 7 &&
              trial.moves[1].prior > trial.moves[2].prior,
          "ranked clear alternatives");
    p.lastUndo = 5;
    check(review->otherRoute(p, original, trial.moves) == 2 && trial.moves[1].action == 7,
          "repeated undo during clear");
    p.lastUndo = -1;
    check(!review->propose(p, MOVE, trial), "route changed an item");
    p.lastUndo = 5;
    scores[routes.idx(7)] = 0;
    check(!review->otherRoute(p, original, trial.moves), "alternative revisits the undone tile");
}

void timedPressure() {
    auto engine = std::make_unique<Engine>();
    const auto layout = columns(60, 8);
    auto state = frame(60, 8);
    state[0] = Lightning;
    state[59] = 0;
    state[63] = 12;
    state[57] = 10;
    Public p{};
    check(engine->prepare(layout.data(), layout.size()) &&
              engine->decode(state.data(), state.size(), p), "timed tray frame");
    check(Solver::timedPressure(p), "missed two remaining bolts");
    check(!Solver::legalItem(p, MOVE) && Solver::legalItem(p, MOVE, Solver::timedPressure(p)),
          "transfer before revival");
    auto& solver = engine->solver;
    int pick = solver.timedItems(p, 6, nullptr);
    check(pick == 6 || Engine::selectable(p, pick) || Solver::legalItem(p, pick, true),
          "unavailable item or probe");
    check(pick == solver.timedItems(p, 6, nullptr), "nondeterministic item comparison");
    // The two ones in the tray can clear through one observed blocker.
    p.face[13] = 1;
    p.known.set(13);
    solver.check.count = 0;
    check(solver.timedItems(p, 5, nullptr) == 5 && !solver.check.count,
          "compared items over a known clear");
    p.tick[6] = 4;
    p.face[6] = 17;
    check(!Solver::timedPressure(p), "ignored a live timer");
    p.tick[6] = 0;
    p.collected = 11;
    check(!Solver::timedPressure(p), "overrode final approach");
    p.collected = 12;
    check(!Solver::timedPressure(p), "reused early item comparison after payout");
    p.goal = 10;
    p.collected = 8;
    check(!Solver::timedPressure(p), "changed legacy timer policy");
}

void special() {
    auto engine = std::make_unique<Engine>();
    auto map = columns(60, 8);
    auto s = frame(60, 8);
    map.insert(map.end(), {15, 0, 0});
    for (int i = 0; i < 15; ++i) map.insert(map.end(), {i < 5 ? 6 : 3, i == 5 ? 3 : 0});
    s[0] = Color;
    for (int i : {5, 14, 24}) s[Engine::header + i] |= 512;
    Public p{};
    check(engine->prepare(map.data(), map.size()) && engine->decode(s.data(), s.size(), p), "rotating frame");
    check(Review::applies(p), "rotating review");
    auto ask = [&]() { return engine->recommend(map.data(), map.size(), s.data(), s.size()); };
    int choice = ask();
    check(choice != -1 && choice == ask(), "unstable color result");
    s = reversedPalette(s);
    check(choice == ask(), "color advice depends on local face numbering");
    auto& stock = engine->alternativesReview->stock;
    check(stock.fit(p, true) && stock.conditioned, "color inventory");
    World w;
    Pattern batch;
    Stream random{321};
    check(w.make(p, random, stock, batch), "color hypothesis");
    int pool[K];
    Review::plainPool(w, pool);
    int size = 0;
    for (int x : pool) size += x;
    check(size == p.live.count() - p.known.count() - 2 && !pool[5], "redraw counted as regular reveal");
    auto key = Review::stateKey(p);
    p.color.clear(5);
    check(key != Review::stateKey(p), "frozen card reused a rotating state");
    key = Review::stateKey(p);
    p.colors[16]++;
    check(key != Review::stateKey(p), "different frozen symbol counts shared a review");
    key = Review::stateKey(p);
    p.shown ^= 1u << 2;
    check(key != Review::stateKey(p), "different known rotating symbols shared a review");
    p.active = 207;
    check(!Review::applies(p), "premature color review");

    p = {};
    s = frame(60, 8);
    s[0] = Lightning;
    s[3] = 1;
    s[Engine::header + 6] = 256 | 1024 | 17;
    map = columns(60, 8);
    check(engine->prepare(map.data(), map.size()) && engine->decode(s.data(), s.size(), p), "paid frame");
    check(Review::applies(p) && p.paid(), "paid review");
    choice = ask();
    check(choice != -1 && choice == ask(), "unstable paid result");
    s = reversedPalette(s);
    check(choice == ask(), "lightning advice depends on local face numbering");
    p.tray.face[4] = p.undoFace = 17;
    p.tray.count[4] = 0;
    p.tray.count[17] = 1;
    p.used[17] = 9;
    Public view{};
    check(alternatives::Scorer::ordinaryView(p, view) && view.mode == Ordinary && view.used[16] == 9 &&
              view.tray.count[16] == 1 && view.undoFace == 16 && view.face[6] == 16 &&
              view.tray.face[4] == 16 && p.face[6] == 17 && p.tray.face[4] == 17,
          "paid transfer changed public observations");
    p.face[8] = 16;
    check(!alternatives::Scorer::ordinaryView(p, view), "colliding face embeddings");
    p.face[8] = 8;
    p.used[16] = 3;
    check(!alternatives::Scorer::ordinaryView(p, view), "merged spent kinds");
}

void budget() {
    Review::Candidate weak[] = {{1, 0, 0, 0, 0}, {2, 0, 0, .024f, .000144f}};
    check(Review::narrow(weak, 2, 4, true) == -1, "standard shortlist");
    check(Review::narrow(weak, 2, 4, true, true) == 0, "wide shortlist still sampling");
    Public state{};
    state.mode = Ordinary;
    state.tray.n = 6;
    check(Review::limits(state, true, true).draws == 12 && Review::limits(state, false, false).draws == 24,
          "full tray route budget affected item comparison");
    state.tray.n = 5;
    check(Review::limits(state, true, true).draws == 20, "ordinary route budget");

    Review::Candidate c[] = {{1, 0, 0, 4, 0}, {2, 0, 0, 4, 0}, {3, 0, 0, 3.96f, .3f}, {4, 0, 0, 4.40f, .02f}};
    check(Review::narrow(c, 4, 8, false) == -1, "all options dropped");
    check(!c[0].dropped && c[1].dropped, "incumbent or identical play");
    check(!c[2].dropped && !c[3].dropped, "uncertain option or leader dropped");
    c[0].total = 8;
    c[2].total = c[3].total = 6;
    c[2].squares = c[3].squares = 1;
    check(Review::narrow(c, 4, 12, false) == 0, "continued after all alternatives lost");
    Review::Candidate d[4] = {{5, 0, 0, 0, 0}};
    int n = 1, action = 10;
    for (int a : {1, 3, 2, 4, 4, 1}) Review::offer(d, n, 3, action++, a, a);
    check(n == 3 && d[0].action == 5 && d[1].action == 13 && d[2].action == 14 && d[3].action == 0,
          "bounded candidate list");
    d[1].total = .4f;
    d[1].squares = .04f;
    check(Review::narrow(d, n, 4, true) == 1 && d[2].dropped, "confident leader did not finish");
}

void shallowStacks() {
    auto engine = std::make_unique<Engine>();
    auto map = columns(180, 8);
    check(engine->prepare(map.data(), map.size()), "shallow layout");
    auto& layout = engine->layout;
    for (int i = 0; i < layout.n; i++) layout.slot[i].span = i < 28 ? 26 : 27;
    layout.slot[27].blind = true;
    auto review = std::make_unique<Review>(layout);
    check(review->shallow.count() == 27 && !review->shallow.test(27), "blind piles are separate");
    Public p{};
    p.mode = Ordinary;
    p.active = 150;
    for (int i = 0; i < p.active; i++) p.live.set(i);
    p.live.clear(0);
    p.live.set(150);
    check(review->shallowValue(p) == 0, "default plan changed");
    review->conserve = true;
    const float fewer = review->shallowValue(p);
    p.live.set(0);
    p.live.clear(150);
    check(fewer < 0 && review->shallowValue(p) > fewer, "missing credit for preserved stock");
    p.active = 90;
    check(review->shallowValue(p) == 0, "stock bonus carried into late play");
}

void boundary() {
    auto engine = std::make_unique<Engine>();
    auto map = columns(60, 8);
    // Five symbols with six copies and ten symbols with three copies.
    map.insert(map.end(), {15, 0, 0});
    for (int i = 0; i < 15; ++i) map.insert(map.end(), {i < 5 ? 6 : 3, 0});
    auto s = frame(60, 8);
    auto ask = [&]() { return engine->recommend(map.data(), map.size(), s.data(), s.size()); };
    const int first = ask();
    check(first != -1 && first == ask(), "unstable proposal");
    check(engine->alternativesReview && engine->alternativesReview->stock.conditioned, "supply omitted");
    const auto original = s;
    s = reversedPalette(s);
    check(first == ask() && reversedPalette(s) == original,
          "ordinary advice depends on local face numbering");
    s[62] = 1;
    const int counted = ask();
    check(counted != -1 && engine->alternativesReview->scorer.byQuota, "balanced model missing");
    s = reversedPalette(s);
    check(ask() == counted, "balanced advice depends on palette order");
    s = original;
    check(ask() == first && !engine->alternativesReview->scorer.byQuota, "model selection leaked");
    s[62] = 2;
    check(ask() != -1 && engine->alternativesReview->conserve, "shallow stock plan");
    s[62] = 1;
    check(ask() == counted && !engine->alternativesReview->conserve, "stale stock credit");
    const auto full = map;
    map = columns(60, 8);
    const int omitted = ask();
    check(omitted != -1 && !engine->alternativesReview->scorer.byQuota, "invented counts");
    s[62] = 0;
    check(ask() == omitted, "legacy template fallback");
    map = full;
    s = original;
    for (int f : {0, 1, 2, 3, 7}) {
        s[5] = f;
        check(ask() == -1, "invalid tray");
    }
    s = frame(60, 8);
    s[4] = 0;
    check(ask() == s[6], "no item permission");
    s = frame(60, 8);
    s[Engine::header + 13] |= 1;
    s[6] = 5;
    check(ask() == s[6], "ignored covered clear");
    // A different layout must rebuild pile membership. A wide front
    // exceeds the action encoder's capacity and leaves the pick intact.
    map = columns(90, 25);
    s = frame(90, 25);
    check(ask() == s[6], "wide surface fallback");
    map = columns(252, 9);
    s = frame(252, 9);
    check(ask() == -1, "early review");
    check(!engine->alternativesReview, "stale pile analysis");
    alternatives::Piles piles{};
    piles.analyze(engine->layout);
    check(piles.nGroups == alternatives::Piles::capacity, "pile capacity");
}
} // namespace

int main() {
    routes();
    clearChoice();
    timedPressure();
    special();
    budget();
    shallowStacks();
    boundary();
    std::cout << "Tray routes, pressure review, item guards and supply passed.\n";
}
