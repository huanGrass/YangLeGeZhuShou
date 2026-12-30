"""Find a high-scoring replay from the digits of a saved ten opening.

Optional offline tool. Requires python-sat. The search deliberately restricts
the groups it tries, so failure never establishes an upper bound.
"""

import argparse
import json
import re
import time
from collections import Counter
from pathlib import Path

from pysat.card import CardEnc, EncType
from pysat.formula import IDPool
from pysat.solvers import Solver


def bounds(group):
    cols = [i % 10 for i in group]
    return min(group) // 10 * 10 + min(cols), max(group) // 10 * 10 + max(cols)


def rectangle(a, b):
    return [i for i in range(a, b + 1) if a % 10 <= i % 10 <= b % 10]


def candidates(digits):
    # Try compact pairs, aligned triples and narrow triples that can take
    # the most abundant unpaired large digit.
    where = [[i for i, d in enumerate(digits) if d == v] for v in range(10)]
    surplus = max(range(6, 10), key=lambda v: len(where[v]) - len(where[10 - v]))
    groups = []
    for i, x in enumerate(digits):
        for j in where[10 - x]:
            if i >= j:
                continue
            h, w = (j // 10 - i // 10 + 1), abs(j % 10 - i % 10) + 1
            if h * w <= 48 and min(h, w) <= 6:
                groups.append((i, j))
        for j in range(i + 1, 160):
            z = 10 - x - digits[j]
            if z <= 0:
                continue
            for k in where[z]:
                if k <= j:
                    continue
                h = k // 10 - i // 10 + 1
                w = max(i % 10, j % 10, k % 10) - min(i % 10, j % 10, k % 10) + 1
                if min(h, w) == 1:
                    groups.append((i, j, k))
                elif min(h, w) == 2 and h * w <= 12 and surplus in (x, digits[j], z):
                    if any(
                        abs(u // 10 - v // 10) + abs(u % 10 - v % 10) == 1
                        for u, v in ((i, j), (j, k), (i, k))
                    ):
                        groups.append((i, j, k))
    return sorted(groups)


def bits(cells):
    return sum(1 << i for i in cells)


def indices(mask):
    while mask:
        bit = mask & -mask
        mask -= bit
        yield bit.bit_length() - 1


def simplify(groups, passes=6):
    # Every other cell inside a group's rectangle has to disappear earlier.
    rows = [(g, bits(g), bits(rectangle(*bounds(g))) ^ bits(g)) for g in groups]
    for _ in range(passes):
        reachable = 0
        while True:
            old = reachable
            for _, members, before in rows:
                if not before & ~reachable:
                    reachable |= members
            if reachable == old:
                break
        possible = [row for row in rows if not row[2] & ~reachable]
        owners, uses = [0] * 160, [0] * 160
        for j, (group, members, before) in enumerate(possible):
            for i in group:
                owners[i] |= 1 << j
            for i in indices(members | before):
                uses[i] |= 1 << j
        reduced = []
        for group, members, before in possible:
            conflicts = 0
            for i in group:
                conflicts |= uses[i]
            # A unique possible predecessor forces its own prerequisites.
            pending = before
            while pending and not (members & before):
                bit = pending & -pending
                pending -= bit
                options = owners[bit.bit_length() - 1] & ~conflicts
                if not options:
                    before |= members
                    break
                if options & (options - 1) == 0:
                    _, cells, need = possible[options.bit_length() - 1]
                    pending |= (cells | need) & ~before
                    before |= cells | need
            if not members & before:
                reduced.append((group, members, before))
        if rows == reduced:
            break
        rows = reduced
    return [g for g, _, _ in rows], [set(indices(b)) for _, _, b in rows]


def order_or_cut(solver, groups, variables, deps):
    model = solver.get_model()
    active = {i for i, v in enumerate(variables) if model[v - 1] > 0}
    path, taken = [], set()
    while active:
        ready = [i for i in active if deps[i] <= taken]
        if not ready:
            break
        for i in ready:
            path.append(bounds(groups[i]))
            active.remove(i)
            taken.update(groups[i])
    if not active:
        return path

    # Block only the cycles that make this combination impossible.
    owner = {k: i for i in active for k in groups[i]}
    graph = {i: {owner[k] for k in deps[i] - taken} for i in active}
    cycles = set()
    for i in graph:
        queue, seen = [(i, [i])], {i}
        for node, route in queue:
            if i in graph[node]:
                cycles.add(tuple(sorted(route)))
                break
            for nxt in graph[node] - seen:
                queue.append((nxt, route + [nxt]))
                seen.add(nxt)
    if not cycles:
        raise RuntimeError("missing predecessor")
    for cycle in cycles:
        solver.add_clause([-variables[i] for i in cycle])
    return None


def hard_cells(digits, groups, deps, target):
    # A large digit is hard to remove when it has few partners, they need
    # many earlier moves, and the surrounding cells are also mostly large.
    options = [0.0] * len(digits)
    for group, before in zip(groups, deps):
        weight = (1 + len(before)) ** -1.5
        for i in group:
            options[i] += weight

    def mobility(i):
        y, x = divmod(i, 10)
        a = max(y - 2, 0) * 10 + max(x - 2, 0)
        b = min(y + 2, 15) * 10 + min(x + 2, 9)
        neighbors = rectangle(a, b)
        average = (sum(digits[j] for j in neighbors) - digits[i]) / (len(neighbors) - 1)
        return options[i] / average**4

    large = (i for i, d in enumerate(digits) if d > 5)
    return set(sorted(large, key=mobility)[: (161 - target) // 2])


def solve(digits, target, deadline):
    # A single pass is enough for ranking. Refine only the surviving groups.
    groups, deps = simplify(candidates(digits), passes=1)
    # Reserve half the allowed leftovers provisionally. Any rectangle crossing
    # one is blocked in this pass. Keep the unrestricted candidate list for retry.
    skip = hard_cells(digits, groups, deps, target)
    if skip and time.perf_counter() < deadline:
        reduced = [g for g in groups if skip.isdisjoint(rectangle(*bounds(g)))]
        now = time.perf_counter()
        route = search(
            digits, target, min(deadline, now + 1.0), *simplify(reduced), fast=True
        )
        if route:
            return route
    if time.perf_counter() < deadline:
        return search(digits, target, deadline, *simplify(groups))
    return None


def search(digits, target, deadline, groups, deps, fast=False):
    pool = IDPool(start_from=161)
    variables = [pool.id(g) for g in groups]
    own = [[] for _ in digits]
    with Solver(name="cadical195") as solver:
        # Variables 1..160 indicate consumed cells. No cell has two owners.
        for j, (g, before) in enumerate(zip(groups, deps)):
            for k in g:
                own[k].append(j)
            for k in set(g) | before:
                solver.add_clause([-variables[j], k + 1])
        cells = {i for i in range(160) if own[i]}
        if len(cells) < target:
            return None
        for i in range(160):
            if not own[i]:
                solver.add_clause([-i - 1])
        for i in cells:
            row = [variables[j] for j in own[i]]
            solver.add_clause([-i - 1] + row)
            if len(row) > 1:
                enc = EncType.pairwise if len(row) < 8 else EncType.seqcounter
                solver.append_formula(CardEnc.atmost(row, 1, vpool=pool, encoding=enc))
        for i, group in enumerate(groups):
            for k in deps[i]:
                earlier = []
                for j in own[k]:
                    if deps[j].isdisjoint(group):
                        earlier.append(variables[j])
                    elif j < i:
                        solver.add_clause([-variables[i], -variables[j]])
                if len(earlier) < 6 or 2 * len(earlier) < len(own[k]):
                    solver.add_clause([-variables[i]] + earlier)

        # Focus the fast pass on spending scarce small digits and all ones.
        counts = Counter(digits)
        for i in cells:
            d = digits[i]
            if d == 1 or (d < 5 and counts[d] < counts[10 - d]):
                solver.add_clause([i + 1])
        small = [-i - 1 for i in cells if digits[i] <= 5]
        solver.append_formula(
            CardEnc.atmost(small, 2, vpool=pool, encoding=EncType.seqcounter)
        )
        solver.append_formula(
            CardEnc.atmost(
                [-i - 1 for i in cells],
                len(cells) - target,
                vpool=pool,
                encoding=EncType.totalizer if fast else EncType.seqcounter,
            )
        )
        solver.set_phases([-v for v in variables])
        while time.perf_counter() < deadline:
            solver.conf_budget(8000 if fast else 16000)
            result = solver.solve_limited()
            if result is False:
                break
            if result:
                route = order_or_cut(solver, groups, variables, deps)
                if route:
                    return route
    return None


def replay(digits, route):
    board = digits.copy()
    for a, b in route:
        if not (0 <= a <= b < 160 and a % 10 <= b % 10):
            raise ValueError("invalid rectangle")
        cells = rectangle(a, b)
        if sum(board[i] for i in cells) != 10:
            raise ValueError("invalid removal")
        for i in cells:
            board[i] = 0
    return board.count(0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("opening", type=Path)
    parser.add_argument("--target", type=int, default=139)
    parser.add_argument("--seconds", type=float, default=5, help="soft time budget")
    parser.add_argument("--check-only", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.target <= 160 or not 0 < args.seconds < float("inf"):
        parser.error("expected a target from 1 to 160 and a positive time budget")
    start = time.perf_counter()
    data = json.loads(args.opening.read_text(encoding="utf-8-sig"))
    rows = data["rows"]
    if (
        not isinstance(rows, list)
        or len(rows) != 16
        or not all(isinstance(r, str) and re.fullmatch("[1-9]{10}", r) for r in rows)
    ):
        parser.error("expected a complete 16 x 10 opening")
    digits = list(map(int, "".join(rows)))
    route = solve(digits, args.target, start + args.seconds)
    if not route:
        print("No route found in the restricted search. Existing files unchanged.")
        return 1
    score = replay(digits, route)
    if score < args.target:
        raise ValueError("score below target")
    print(f"{score} points, {len(route)} steps, {time.perf_counter() - start:.3f} s")
    if not args.check_only:
        if not re.fullmatch("ten-[0-9]+", args.opening.stem):
            parser.error("use a saved ten-<timestamp>.json opening or --check-only")
        dest = args.opening.parent / "replays" / f"{args.opening.stem}-{score}.json"
        dest.parent.mkdir(exist_ok=True)
        record = dict(
            version=1,
            rows=rows,
            savedAt=data.get("savedAt"),
            score=score,
            moves=route,
            source="offline-fast",
        )
        try:
            with dest.open("x", encoding="utf-8") as output:
                json.dump(record, output)
        except FileExistsError:
            print("Kept existing replay")
        print(dest)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
