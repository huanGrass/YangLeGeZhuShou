// Exercise the public inventory independently of action ranking.
#include "../../native/mapped/sampling.hpp"
#include <iostream>
#include <memory>
#include <stdexcept>

using namespace tiles::mapped;

namespace {
void require(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

Public position(Layout& layout, int size, int mode) {
    layout.n = size;
    Public p{};
    p.g = &layout;
    p.active = size;
    p.mode = mode;
    p.undo = p.lastUndo = -1;
    for (int i = 0; i < size; i++) p.live.set(i);
    return p;
}

void show(Public& p, int i, int face) {
    p.ready.set(i);
    p.known.set(i);
    p.face[i] = face;
}

void unequal() {
    auto layout = std::make_unique<Layout>();
    auto p = position(*layout, 9, Ordinary);
    const int32_t input[] = {2, 0, 0, 3, 0, 6, 0};
    require(layout->supply.read(input, std::size(input), p.active), "valid uneven supply");
    show(p, 0, 16);
    show(p, 1, 7);
    show(p, 2, 7);
    Inventory inventory;
    require(inventory.fit(p, true) && inventory.conditioned, "missing supply");
    Stream stream{18339601};
    Pattern pattern;
    int larger = 0;
    constexpr int samples = 20000;
    for (int i = 0; i < samples; i++) {
        Pool bag, roll;
        require(inventory.draw(stream, bag, roll, pattern) && bag.n == 6 && !roll.n, "incorrect size");
        const auto count = std::count(bag.faces, bag.faces + bag.n, 7);
        const auto other = std::count(bag.faces, bag.faces + bag.n, 16);
        require(count + other == 6 && (count == 1 || count == 4), "impossible assignment");
        larger += count == 4;
    }
    // The two assignments have weights 3 * 6 * 5 and 6 * 3 * 2.
    require(std::abs(double(larger) / samples - 5. / 7) < .015, "biased assignment");
    show(p, 3, 5);
    require(inventory.fit(p, true) && !inventory.conditioned, "contradictory kind should fall back");
}

void expectation() {
    auto layout = std::make_unique<Layout>();
    auto p = position(*layout, 9, Ordinary);
    auto& supply = layout->supply;
    const int32_t input[] = {2, 0, 0, 3, 0, 6, 0};
    int visible[K]{};
    BalancedEstimate estimate;
    require(!estimate.fit(p, visible), "counts without supply");
    require(supply.read(input, std::size(input), p.active), "unknown palette");
    require(estimate.fit(p, visible), "fresh estimates");
    for (int f = 1; f <= 16; ++f) {
        require(estimate.extra[f] == 1.f / 16 && estimate.unseen[f] == 9.f / 16,
                "missing labels are not symmetric");
    }

    auto near = [](float x, double y) { return std::abs(x - y) < 1e-6; };
    visible[7] = 1;
    require(estimate.fit(p, visible) && near(estimate.extra[7], 2. / 3) &&
                near(estimate.extra[16], 1. / 45) && near(estimate.unseen[16], 4. / 15),
            "unassigned labels must include absent symbols");
    visible[7] = 2;
    visible[16] = 1;
    require(estimate.fit(p, visible) && near(estimate.extra[7], 5. / 7) && near(estimate.extra[16], 2. / 7) &&
                near(estimate.unseen[7], 22. / 7) && near(estimate.unseen[16], 20. / 7),
            "two quota marginals");
    visible[12] = 1;
    require(!estimate.fit(p, visible), "too many labels");
    visible[12] = 0;
    p.used[7] = 3;
    require(!estimate.fit(p, visible), "incomplete totals");
    p.active -= 3;
    require(estimate.fit(p, visible) && estimate.extra[7] == 1 && estimate.unseen[7] == 1 &&
                !estimate.extra[16] && estimate.unseen[16] == 2,
            "guaranteed extra triple");
    visible[16] = 4;
    require(!estimate.fit(p, visible), "extra triple assigned twice");
    visible[16] = 0;
    visible[7] = 4;
    require(!estimate.fit(p, visible), "too many copies");

    const int32_t wide[] = {2, 0, 0, 3, 0, 9, 0};
    require(supply.read(wide, std::size(wide), 12) && !supply.baseCount(12), "uneven deck");
    const int32_t colors[] = {2, 0, 0, 3, 3, 6, 0};
    require(supply.read(colors, std::size(colors), 9) && !supply.baseCount(9), "rotating deck");
}

// Cross-check the forward/backward totals against direct enumeration.
// Include an absent label in the 15-symbol case and a forced extra triple.
void allAssignments() {
    for (const int kinds : {15, 16}) {
        auto layout = std::make_unique<Layout>();
        const int n = 9 * kinds + 3 * (kinds / 2);
        auto p = position(*layout, n, Ordinary);
        int amounts[16]{};
        std::vector<int32_t> input{kinds, 0, 0};
        for (int i = 0; i < kinds; ++i) {
            amounts[i] = i < kinds / 2 ? 12 : 9;
            input.insert(input.end(), {amounts[i], 0});
        }
        require(layout->supply.read(input.data(), input.size(), n), "assignment layout");
        p.used[3] = 3;
        p.active -= 3;
        const int visible[K] = {0, 8, 8, 2, 11, 0, 1};
        BalancedEstimate x;
        require(x.fit(p, visible), "marginal fit");
        std::sort(std::begin(amounts), std::end(amounts));
        double weight = 0, extra[K]{}, remaining[K]{};
        do {
            double w = 1;
            for (int f = 1; f <= 16 && w; ++f) {
                const int seen = visible[f] + p.used[f];
                if (seen > amounts[f - 1])
                    w = 0;
                else
                    for (int i = 0; i < seen; ++i) w *= amounts[f - 1] - i;
            }
            if (!w) continue;
            weight += w;
            for (int f = 1; f <= 16; ++f) {
                remaining[f] += w * (amounts[f - 1] - visible[f] - p.used[f]);
                if (amounts[f - 1] == 12) extra[f] += w;
            }
        } while (std::next_permutation(std::begin(amounts), std::end(amounts)));
        require(weight > 0, "no valid assignments");
        for (int f = 1; f <= 16; ++f) {
            require(std::abs(extra[f] / weight - x.extra[f]) < 1e-6, "extra triple probability");
            require(std::abs(remaining[f] / weight - x.unseen[f]) < 1e-6, "remaining count expectation");
        }
    }
}

void balanced() {
    for (const int kinds : {15, 16}) {
        auto layout = std::make_unique<Layout>();
        auto p = position(*layout, 246, Ordinary);
        std::vector<int32_t> input{kinds, 0, 0};
        for (int i = 0; i < kinds; ++i) {
            input.push_back(i < 82 - kinds * 5 ? 18 : 15);
            input.push_back(0);
            if (i) show(p, i, 17 - i);
        }
        Inventory before, after;
        require(layout->supply.read(input.data(), input.size(), p.active), "balanced layout");
        require(after.fit(p, true) && after.conditioned, "missing kind should constrain the draw");
        // The last kind is only known from a previous clear. Its ID is
        // unrelated to the order of the quota list.
        p.used[1] = 3;
        p.active -= 3;
        for (int i = p.active; i < layout->n; ++i) p.live.clear(i);
        require(after.fit(p, true) && !after.conditioned && after.uniform, "balanced fast path");
        layout->supply = {};
        require(before.fit(p, true) && before.uniform, "legacy balanced draw");
        Stream x{3482}, y{3482};
        Pattern a, b;
        for (int trial = 0; trial < 32; ++trial) {
            Pool oldBag, oldColors, newBag, newColors;
            require(before.draw(x, oldBag, oldColors, a) && after.draw(y, newBag, newColors, b) &&
                        oldBag.n == newBag.n && oldBag.n == p.active - kinds + 1 && !oldColors.n &&
                        !newColors.n && x.x == y.x &&
                        std::equal(oldBag.faces, oldBag.faces + oldBag.n, newBag.faces),
                    "redundant metadata changed an exact draw");
        }
    }
}

void distinctQuotas() {
    auto layout = std::make_unique<Layout>();
    auto p = position(*layout, 216, Color);
    int32_t words[35]{16};
    for (int i = 0; i < 16; ++i) {
        words[3 + 2 * i] = 3 * (i / 2 + 1);
        words[4 + 2 * i] = 3 * (i % 2);
    }
    for (int i = 0; i < 24; ++i) p.color.set(i);
    require(layout->supply.read(words, std::size(words), p.active), "16 distinct pairs");
    Inventory inventory;
    require(inventory.fit(p, true) && inventory.conditioned, "large valid inventory ignored");
    Stream stream{312891};
    Pattern pattern;
    for (int i = 0; i < 12; ++i) {
        Pool tiles, changes;
        require(inventory.draw(stream, tiles, changes, pattern) && tiles.n == 192 && changes.n == 24,
                "incorrect large draw");
        bool seen[16]{};
        for (int f = 1; f <= 16; ++f) {
            const int normal = std::count(tiles.faces, tiles.faces + tiles.n, f);
            const int rotating = std::count(changes.faces, changes.faces + changes.n, f);
            const int idx = ((normal + rotating) / 3 - 1) * 2 + int(rotating != 0);
            require(normal % 3 == 0 && (rotating == 0 || rotating == 3) && idx >= 0 && idx < 16 && !seen[idx],
                    "quota pair lost");
            seen[idx] = true;
        }
    }
}

void rotating() {
    auto layout = std::make_unique<Layout>();
    auto p = position(*layout, 12, Color);
    const int32_t input[] = {3, 0, 0, 3, 3, 3, 0, 6, 3};
    require(layout->supply.read(input, std::size(input), p.active), "rotating supply");
    // Face 9 has a frozen pick and a plain copy. The other observed
    // rotating kind has no plain copies. A redraw cannot mix the pools.
    for (int i = 0; i < 5; i++) p.color.set(i);
    p.colors[9] = 1;
    show(p, 0, 2);
    show(p, 5, 9);
    show(p, 6, 9);
    show(p, 7, 11);
    Inventory inventory;
    require(inventory.fit(p, true) && inventory.conditioned, "missing color supply");
    Stream stream{8201};
    Pattern pattern;
    for (int i = 0; i < 100; i++) {
        Pool plain, roll;
        require(inventory.draw(stream, plain, roll, pattern), "failed color draw");
        std::sort(plain.faces, plain.faces + plain.n);
        std::sort(roll.faces, roll.faces + roll.n);
        require(plain.n == 4 && plain.faces[0] == 9 && plain.faces[1] == 9 && plain.faces[2] == 11 &&
                    plain.faces[3] == 11,
                "plain inventory");
        require(roll.n == 4 && roll.faces[0] == 2 && roll.faces[1] == 2 && roll.faces[2] == 9 &&
                    roll.faces[3] == 9,
                "rotating inventory");
    }
    p.shown = 1u << 11;
    require(!inventory.fit(p, true) || !inventory.conditioned, "inconsistent rotation accepted");
}

void expiredBolts() {
    auto layout = std::make_unique<Layout>();
    auto p = position(*layout, 18, Lightning);
    for (int i = 2; i < 18; ++i) layout->slot[i].blockers.set(1);
    layout->init();
    const int32_t words[] = {1, 10, 2, 6, 0, 2, 3};
    require(layout->supply.read(words, std::size(words), p.active), "bolt supply");
    show(p, 0, 17);
    show(p, 1, 4);
    Inventory inventory;
    Stream stream{8131213};
    Pattern pattern;
    for (bool before : {true, false}) {
        p.items.shuffle = before;
        p.expired = before ? 1 : 3;
        require(inventory.fit(p, true) && inventory.conditioned, "spent bolt inventory");
        for (int j = 0; j < 24; ++j) {
            World w{};
            require(w.make(p, stream, inventory, pattern), "spent bolt deal");
            if (before) require(w.step(SHUFFLE), "shuffle refused");
            require(w.step(1) && w.p.ready.count() == 17, "failed to expose remaining bolts");
            int timers = 0;
            w.p.ready.each([&](int i) { timers += w.p.tick[i] > 0; });
            require(!w.p.collected && timers == 12 - p.expired && w.p.tick[2] == 4 && w.p.tick[3] == 4,
                    "shuffle restarted a timer or suppressed a protected one");
            w.p.tick[2] = 1;
            require(w.step(3) && w.p.collected == 1 && w.p.expired == p.expired + 1,
                    "collection and expiration were not tracked separately");
        }
    }
}

void lightning() {
    auto layout = std::make_unique<Layout>();
    auto p = position(*layout, 18, Lightning);
    p.items.shuffle = true;
    layout->slot[1].blockers.set(0);
    layout->init();
    const int32_t input[] = {1, 10, 2, 6, 0, 1, 8};
    auto& supply = layout->supply;
    require(supply.read(input, std::size(input), p.active), "lightning supply");
    show(p, 0, 4);
    Inventory inventory;
    require(inventory.fit(p, true) && inventory.conditioned, "missing lightning supply");
    Stream stream{517974};
    Pattern pattern;
    World w{};
    require(w.make(p, stream, inventory, pattern), "lightning draw");
    require(w.hidden[1] == 17 && w.hidden[8] == 17 && std::count(w.hidden, w.hidden + p.active, 17) == 12,
            "fixed or random timers lost");
    require(!w.p.known.test(1) && !w.p.face[1] && !w.p.tick[1] && !w.p.ready.test(1),
            "hidden timer became visible");
    require(w.step(SHUFFLE) && w.hidden[1] == 17 && !w.p.known.test(1), "shuffle moved a covered timer");
    require(w.step(0) && w.p.tick[1] == 4 && w.p.ready.test(1), "timer not started");
    show(p, 8, 4);
    require(inventory.fit(p, true) && !inventory.conditioned, "fixed-slot contradiction");
    p.items.shuffle = false;
    require(inventory.fit(p, true) && inventory.conditioned && inventory.quotas.fixed.test(1) &&
                !inventory.quotas.fixed.test(8) && inventory.quotas.bolts == 11,
            "shuffle may move an expired bolt but must keep covered timers");
    p.items.shuffle = true;
    // Two more live timers are required on a twelve-bolt map. Fixed
    // slots remain protected at ten, then the reward retires all timers.
    auto twelve = position(*layout, 18, Lightning);
    twelve.goal = 12;
    twelve.collected = 9;
    twelve.items.shuffle = true;
    show(twelve, 0, 17);
    twelve.tick[0] = 4;
    require(inventory.fit(twelve, true) && inventory.conditioned && inventory.quotas.fixed.test(1),
            "twelve-bolt quotas missing");
    World timed{};
    timed.p = twelve;
    for (int i = 0; i < 2; ++i) {
        timed.p.tick[0] = 4;
        require(!timed.takeBolt(0) && timed.p.early() && timed.p.collected == 10 + i,
                "premature lightning payout");
    }
    timed.p.tick[0] = 4;
    require(timed.takeBolt(0) && timed.p.paid() && timed.p.collected == 12, "missing twelfth payout");
    p.collected = 10;
    p.active -= 3;
    require(inventory.fit(p, true) && !inventory.conditioned, "unknown reward group");
    p.used[4] = 3;
    require(inventory.fit(p, true) && inventory.conditioned && !inventory.quotas.fixed.any(),
            "reward must retire all fixed timers");
    const int32_t duplicate[] = {1, 10, 2, 6, 0, 1, 1};
    require(!supply.read(duplicate, std::size(duplicate), 18) &&
                !supply.read(input, std::size(input) - 1, 18),
            "invalid layout suffix accepted");

    const int32_t boltsOnly[] = {0, 17, 1, 1};
    p = position(*layout, 18, Lightning);
    p.items.shuffle = true;
    show(p, 0, 17);
    require(supply.read(boltsOnly, std::size(boltsOnly), p.active) && inventory.fit(p, true) &&
                inventory.conditioned && inventory.quotas.fixed.test(1) && inventory.quotas.bolts == 16,
            "empty regular palette lost fixed bolt");
}
} // namespace

int main() {
    unequal();
    expectation();
    allAssignments();
    balanced();
    distinctQuotas();
    rotating();
    expiredBolts();
    lightning();
    std::cout << "Quota checks passed\n";
}
