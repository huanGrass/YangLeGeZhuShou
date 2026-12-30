#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstring>

namespace tiles::mapped {
// Optional fast path for screen_pressure.mjs. Only the coefficients and
// public geometry features cross this boundary. Argmax stays in JS.
struct Surface {
    static constexpr size_t features = 62, hidden = 48, narrow = 24;
    static constexpr size_t parameters = (features + 1) * hidden + (hidden + 1) * narrow + narrow + 1;

    // ArrayBuffers need not be aligned to a native double.
    static double get(const unsigned char* data, size_t i) {
        double x;
        std::memcpy(&x, data + i * sizeof(double), sizeof(x));
        return x;
    }

    template <size_t N>
    static double linear(const unsigned char*& row, const std::array<double, N>& x) {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
        // Match the JS bias-first addition order, including on arm64.
        double y = get(row, N);
        for (size_t i = 0; i < N; ++i) y += x[i] * get(row, i);
        row += (N + 1) * sizeof(double);
        return y;
    }

    static constexpr int width = 512, half = 4, maxCards = 96, maxPicks = 320;
    static constexpr int extent = maxCards + maxPicks;
    static constexpr size_t header = parameters + extent + 1;
    struct Group {
        int size = 0, total = 0, peak = 0, shown = 0;
    };
    struct Cell {
        int site, count, height;
        bool visible, top;
        Group* group;
        int x() const { return site % width; }
        int y() const { return site / width; }
        int distance(const Cell& c) const { return std::max(std::abs(x() - c.x()), std::abs(y() - c.y())); }
    };
    struct Bounds {
        int left = width, right = 0, top = width, bottom = 0;
        void include(const Cell& c) {
            left = std::min(left, c.x());
            right = std::max(right, c.x());
            top = std::min(top, c.y());
            bottom = std::max(bottom, c.y());
        }
        int dx(const Cell& c) const { return std::min(c.x() - left, right - c.x()); }
        int dy(const Cell& c) const { return std::min(c.y() - top, bottom - c.y()); }
    };

    // The board lattice includes empty space and gaps between stacks.
    // Store only its observed sites, in a bounded per-request workspace.
    struct Grid {
        static constexpr unsigned capacity = 1024;
        static_assert(extent * 2 < capacity);
        int used = 0, tops = 0;
        Cell cells[extent]{};
        Cell* table[capacity]{};
        Cell* cards[maxCards]{};
        Group groups[extent];
        Bounds all, visible;

        Cell*& lookup(int site) {
            unsigned i = (static_cast<unsigned>(site) * 2654435769u) >> 22;
            while (table[i] && table[i]->site != site) i = (i + 1) % capacity;
            return table[i];
        }
        Cell& insert(int site) {
            auto& slot = lookup(site);
            if (!slot) {
                slot = cells + used++;
                slot->site = site;
                all.include(*slot);
            }
            return *slot;
        }
        void pick(int site) {
            auto& c = insert(site);
            int peak = 0;
            for (int v = -1; v <= 1; ++v)
                for (int u = -1; u <= 1; ++u)
                    if (auto* p = lookup(site + half * (u + width * v))) peak = std::max(peak, p->height);
            c.height = peak + 1;
            ++c.count;
        }
        void show(int i, int site) {
            if (site == -1) return;
            auto& c = insert(site);
            cards[i] = &c;
            visible.include(c);
            c.visible = true;
            // Match frame order, including repeated positions. This flag
            // is only a feature and never decides whether a card is free.
            for (int j = 0; j < i; ++j)
                if (cards[j] && c.distance(*cards[j]) < 2 * half) return;
            c.top = true;
            ++tops;
        }
        void connect() {
            Cell* queue[extent];
            for (int i = 0; i < used; ++i) {
                if (cells[i].group) continue;
                auto& g = groups[i];
                cells[i].group = &g;
                queue[0] = &cells[i];
                int tail = 1;
                for (int j = 0; j < tail; ++j) {
                    const Cell& c = *queue[j];
                    ++g.size;
                    g.total += c.count;
                    g.peak = std::max(g.peak, c.height);
                    g.shown += c.visible;
                    for (int v = -1; v <= 1; ++v) {
                        for (int u = -1; u <= 1; ++u) {
                            auto* p = lookup(c.site + half * (u + width * v));
                            if (!p || p->group) continue;
                            p->group = &g;
                            queue[tail++] = p;
                        }
                    }
                }
            }
        }
        // Same 38 history and 24 surface features as measures() in JS.
        void row(int i, int n, int picks, int shown, const unsigned char* data, std::array<double, features>& x) {
            const Cell& c = *cards[i];
            const auto& g = *c.group;
            int dx = all.dx(c), dy = all.dy(c);
            x[0] = picks;
            x[1] = shown;
            x[2] = c.count;
            x[3] = c.height;
            x[4] = get(data, parameters + g.size);
            x[5] = get(data, parameters + g.total);
            x[6] = g.peak;
            x[7] = g.shown;
            x[8] = std::min(dx, dy);
            x[9] = std::max(dx, dy);
            x[10] = dx;
            x[11] = dy;
            for (int j = 0; j < n; ++j) {
                if (i == j || !cards[j]) continue;
                int d = c.distance(*cards[j]);
                if (d < half || d > 4 * half || d % half) continue;
                int k = d / half - 1;
                if (!k && j < i) ++x[12];
                ++x[14 + k];
                x[34 + k] += std::min(3, cards[j]->count);
            }
            for (int v = -4; v <= 4; ++v) {
                for (int u = -4; u <= 4; ++u) {
                    auto* p = lookup(c.site + half * (u + width * v));
                    if (!p) continue;
                    int a = std::abs(u), b = std::abs(v);
                    int k = std::max(1, std::max(a, b)) - 1;
                    if (p->count) {
                        if (!k) x[13] += p->count * (a ? .5 : 1.) * (b ? .5 : 1.);
                        x[18 + k] += p->count;
                        ++x[22 + k];
                        x[26 + k] = std::max(x[26 + k], double(p->count));
                        x[30 + k] = std::max(x[30 + k], double(p->height));
                    }
                    if ((!a && !b) || (a && b && a != b) || k > 1) continue;
                    const int f = 42 + 10 * k + (a && b ? 5 : 0);
                    x[f] += p->visible;
                    x[f + 1] += p->top;
                    x[f + 2] += p->visible && p->height;
                    x[f + 3] = std::max(x[f + 3], double(p->height));
                    x[f + 4] += p->count;
                }
            }
            x[38] = c.top;
            x[39] = tops;
            x[40] = visible.dx(c);
            x[41] = visible.dy(c);
        }
    };

    // Coefficients, JS log(1+i) table, lengths, visible sites, pick sites.
    // -1 skips a reserve or blind entry. Return the raw scores in place of
    // the visible sites only after validating and reading the whole request.
    static int run(void* data, size_t bytes) {
        if (!data || bytes % sizeof(double)) return 0;
        const size_t count = bytes / sizeof(double);
        if (count < header + 3 || count > header + 2 + extent) return 0;
        auto* base = static_cast<unsigned char*>(data);
        for (size_t i = 0; i < header; ++i)
            if (!std::isfinite(get(base, i))) return 0;
        auto integer = [&](size_t i, int lo, int hi) {
            const double v = get(base, i);
            return v >= lo && v <= hi && v == int(v);
        };
        if (!integer(header, 1, maxCards) || !integer(header + 1, 0, maxPicks)) return 0;
        const int n = int(get(base, header)), picks = int(get(base, header + 1));
        if (count != header + 2 + n + picks) return 0;
        for (int j = 0; j < n + picks; ++j)
            if (!integer(header + 2 + j, j < n ? -1 : 0, width * width - 1)) return 0;
        Grid grid;
        for (int j = 0; j < picks; ++j) grid.pick(int(get(base, header + 2 + n + j)));
        int shown = 0;
        for (int i = 0; i < n; ++i) {
            grid.show(i, int(get(base, header + 2 + i)));
            shown += grid.cards[i] != nullptr;
        }
        grid.connect();
        for (int i = 0; i < n; ++i) {
            if (!grid.cards[i]) continue;
            std::array<double, features> x{};
            std::array<double, hidden> a;
            std::array<double, narrow> b;
            grid.row(i, n, picks, shown, base, x);
            const unsigned char* p = base;
            for (double& y : a) y = std::max(0., linear(p, x));
            for (double& y : b) y = std::max(0., linear(p, a));
            const double out = linear(p, b);
            if (!std::isfinite(out)) return 0;
            std::memcpy(base + (header + 2 + i) * sizeof(double), &out, sizeof(out));
        }
        return n;
    }
};
} // namespace tiles::mapped
