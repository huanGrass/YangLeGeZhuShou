// Verified templates only. After the last item, compare short escape
// routes using the inventory implied by triples. Hidden positions have
// no labels until a pick actually uncovers them in the search.
function position(view, memory) {
    const {cards, tray, active} = view;
    const {shape, live, slots} = memory;
    const nodes = [], indices = new Map();
    const held = new Uint8Array(18), seen = new Uint16Array(18);
    for (const f of tray) {
        if (++held[f] > 2) return null;
        seen[f]++;
    }
    const shown = new Map(cards.map(c => [c.id, c]));
    for (let j = 0; j < live.length; j++) if (live[j]) {
        const id = shape.sequence[j][0];
        if (slots.get(id) !== j) return null;
        const parents = shape.parents[j].filter(p => live[p]).map(p => shape.sequence[p][0]);
        nodes.push({id, parents});
    }
    for (const c of cards) if (c.reserve) nodes.push(c);
    if (nodes.length + tray.length !== active || active % 3) return null;
    const roots = [], face = [], children = nodes.map(() => []);
    const blocked = new Uint16Array(nodes.length);
    nodes.forEach(({id}, i) => indices.set(id, i));
    if (indices.size !== nodes.length || cards.some(c => !indices.has(c.id))) return null;
    let unknown = 0;
    for (const [i, {id, parents}] of nodes.entries()) {
        const c = shown.get(id);
        if (Boolean(c?.ready) !== (parents.length === 0) || (c?.ready && !c.face)) return null;
        if (!parents.length) roots.push(i);
        blocked[i] = parents.length;
        for (const p of parents) {
            const j = indices.get(p);
            if (j === undefined || j >= i) return null;
            children[j].push(i);
        }
        face[i] = c?.face || 0;
        if (face[i]) seen[face[i]]++;
        else unknown++;
    }
    // Eliminated tiles contribute zero modulo three. If the minima account
    // for every unseen tile, the remaining bag is known even without quotas.
    const bag = seen.map(n => (3 - n % 3) % 3);
    const spare = unknown - bag.reduce((a, b) => a + b, 0);
    if (spare < 0 || !unknown) return null;
    return {nodes, roots, held, face, blocked, children, bag, spare, unknown};
}

// A rotating slot draws from a different pool until picked. Split the
// inventory only when the full set of symbols and positions was observed.
function colorPools(p, colors) {
    if (!colors || colors.known.size !== 24 || colors.faces.size !== 8) return null;
    const rotating = new Int16Array(18);
    for (const f of colors.faces) rotating[f] = 3 - colors.taken[f];
    const slots = new Set();
    for (const [i, node] of p.nodes.entries()) if (colors.rotating(node)) {
        if (p.face[i]) rotating[p.face[i]]--;
        else slots.add(i);
    }
    if (rotating.some(n => n < 0) || rotating.reduce((a,b) => a+b,0) !== slots.size) return null;
    const bag = p.bag.map((n,f) => (n + 3 - rotating[f]) % 3);
    const unknown = p.unknown - slots.size;
    const spare = unknown - bag.reduce((a,b) => a+b,0);
    return spare < 0 ? null : {slots, rotating, bag, unknown, spare};
}

// Five occupied slots and no known route. A probe can only help if it
// uncovers a NEW playable copy of a pair. Unaccounted triples get equal
// weight over possible ordinary symbols. This is a ranking heuristic.
function lastChance(p, lastUndo, colors) {
    const {nodes, roots, held, face, blocked, children} = p;
    const pools = colorPools(p, colors);
    const {bag, unknown, spare} = pools ?? p;
    let best = 0, pick = null;
    for (const i of roots) {
        if (nodes[i].id === lastUndo) continue;
        let draws = 0, changes = 0;
        for (const j of children[i]) if (blocked[j] === 1 && !face[j]) {
            if (pools?.slots.has(j)) changes++;
            else draws++;
        }
        if (!draws && !changes) continue;
        let matches = 0, rotating = 0;
        for (let f = 1; f <= 16; f++) {
            if (held[f] + Number(f === face[i]) !== 2) continue;
            matches += bag[f] + spare / 16;
            if (pools) rotating += pools.rotating[f];
        }
        let miss = 1;
        for (let j = 0; j < draws; j++) miss *= Math.max(0, 1 - matches / (unknown - j));
        for (let j = 0; j < changes; j++) miss *= Math.max(0, 1 - rotating / (pools.slots.size - j));
        if (1 - miss > best) { best = 1 - miss; pick = nodes[i].id; }
    }
    return pick;
}

// Maximize the chance of reaching the target before filling the tray.
// Assume an exchangeable bag and reveal a symbol only when it is playable.
// Re-evaluate the real observation after each pick, including any new corners.
function search(p, view, preferred, result) {
    const {nodes, roots, held, face, blocked, children, bag} = p;
    const {tray, active, lastUndo} = view;
    const {routes, hidden} = result;
    const full = active <= 24 && p.unknown <= 8;
    let budget = full ? 2400 : 600;
    const ready = roots.slice(), memo = new Map();
    const limit = Symbol();
    let answer = preferred, remaining = p.unknown;
    const bits = nodes.map((_, i) => 1n << BigInt(i));
    // Keep previously revealed labels in the key even after taking them.
    // Together with the consumed set this also determines the hand and bag.
    const shifts = nodes.map((_, i) => BigInt(nodes.length + i * 5));
    function visit(load, need, key, root = false) {
        if (!need) return 1;
        // With no blockers left the bag guarantees every required match.
        // At six occupied slots we still need a pair to start the clear.
        if (!root && full && ready.length + load === 3 * need)
            return Number(load < 6 || held.includes(2));
        const cached = memo.get(key);
        if (cached !== undefined) return cached;
        if (--budget < 0) throw limit;
        if (load === 6 && !held.includes(2)) return 0;
        for (const i of ready) if (!face[i]) {
            let sum = 0;
            remaining--;
            for (let f = 1; f <= 16; f++) if (bag[f]) {
                face[i] = f;
                const count = bag[f]--;
                sum += count * visit(load, need, key | (BigInt(f) << shifts[i]));
                bag[f]++;
            }
            remaining++;
            face[i] = 0;
            const value = sum / remaining;
            memo.set(key, value);
            return value;
        }
        let best = 0;
        // Evaluate the incumbent first so ties never displace it. A free
        // leaf can wait until it helps finish a triple, since it reveals nothing.
        const n = ready.length;
        for (let priority = root ? 3 : 2; priority >= (load === 6 ? 2 : 0); priority--) {
            let leaves = 0;
            for (let k = 0; k < n; k++) {
                const i = ready[k], id = nodes[i].id, f = face[i], old = held[f];
                const incumbent = root && id === preferred;
                if ((incumbent ? 3 : old) !== priority || (root && id === lastUndo)) continue;
                // Preserve the tray guard's preference for a known escape
                // over a probe, and for exposed matches over covered ones.
                if (root && routes && routes.get(id) !== hidden) continue;
                if (load === 6 && old !== 2) continue;
                if (!incumbent && !children[i].length) {
                    if (leaves & (1 << f)) continue;
                    leaves |= 1 << f;
                    if (!old) {
                        // Clearing three loose copies can itself count for a
                        // short target. In a full solve they can wait until
                        // the board is flat.
                        if (full || load > 4) continue;
                        let copies = 0;
                        for (const j of ready) if (face[j] === f) copies++;
                        if (copies < 3) continue;
                    }
                }
                ready[k] = ready[n - 1];
                ready.pop();
                for (const j of children[i]) if (!--blocked[j]) ready.push(j);
                held[f] = (old + 1) % 3;
                const value = visit(load + (old === 2 ? -2 : 1), need - Number(old === 2), key | bits[i]);
                held[f] = old;
                for (const j of children[i]) blocked[j]++;
                ready[n - 1] = ready[k];
                ready[k] = i;
                ready.length = n;
                if (value > best + 1e-12) {
                    best = value;
                    if (root) answer = id;
                    if (best >= 1 - 1e-12) return 1;
                }
            }
        }
        memo.set(key, best);
        return best;
    }
    try {
        visit(tray.length, full ? active / 3 : 2, 0n, true);
        return answer;
    } catch (e) {
        if (e !== limit) throw e;
        return preferred;
    }
}

// At four occupied slots a fifth pick can reveal a missing third copy,
// or a second copy with another one already in reach. A sixth pick can
// only be rescued by a third copy. Rank both chances before risking the
// first pick. Never promote the hypothetical second pick to advice.
export function probeAtFour(view, memory, result) {
    const {tray, cards, lastUndo, items} = view;
    if (tray.length !== 4 || !result.checked || result.routes || result.changed ||
        typeof result.action !== 'number' || Object.values(items).some(Boolean)) return;
    const {slots, live, shape} = memory;
    const seen = new Set(), held = new Uint8Array(18), available = held.slice();
    const moves = new Map();
    for (const f of tray) held[f]++;
    for (const c of cards) {
        if (c.ready) available[c.face]++;
        const slot = slots.get(c.id);
        if (c.reserve || slot === undefined) continue;
        if (c.face) seen.add(slot);
        if (c.ready) moves.set(slot, {card:c, draws:0, shared:new Map()});
    }
    for (let j = 0; j < live.length; j++) {
        if (!live[j] || seen.has(j)) continue;
        const blockers = shape.blockers[j].filter(i => live[i]);
        if (blockers.length === 1 && moves.has(blockers[0])) moves.get(blockers[0]).draws++;
        if (blockers.length !== 2) continue;
        const a = moves.get(blockers[0]), b = moves.get(blockers[1]);
        if (!a || !b) continue;
        const n = (a.shared.get(b) ?? 0) + 1;
        a.shared.set(b, n);
        b.shared.set(a, n);
    }
    let best = 0, pick = result.action;
    for (const move of moves.values()) {
        const {id, face} = move.card;
        if (id === lastUndo) continue;
        held[face]++;
        available[face]--;
        let pairs = 0, singles = 0, follow = 0;
        for (let f = 1; f < held.length; f++) {
            if (held[f] === 2) pairs++;
            if (held[f] === 1 && available[f]) singles++;
        }
        for (const other of moves.values()) if (other !== move) {
            const draws = other.draws + (move.shared.get(other) ?? 0);
            const targets = pairs + Number(held[other.card.face] === 1);
            follow = Math.max(follow, draws * targets);
        }
        held[face]--;
        available[face]++;
        // These are opportunities, not probabilities. Later draws are
        // less useful since the first reveal can change the next move.
        const score = move.draws * (pairs + singles) + .8 * follow;
        if (score > best || (score === best && id === result.action)) {
            best = score;
            pick = id;
        }
    }
    if (best && pick !== result.action) {
        result.action = pick;
        result.changed = true;
        result.risk = '没有确定三消。先试探一张，等新牌露出后再判断。';
    }
}

export function forecastExit(view, memory, result, colors = null) {
    const {tray, active, lastUndo} = view;
    if (!result.checked || tray.length > 5 || (active > 42 && result.action != null) ||
        memory.partial || memory.paid ||
        tray.includes(17) || view.cards.some(c => c.face === 17)) return;
    const p = position(view, memory);
    if (!p) return;
    let next = result.action;
    if (next == null && tray.length === 5) next = lastChance(p, lastUndo, colors);
    // A clear reshuffles the remaining colors. A static multi-clear
    // search becomes valid again once at most one can still change.
    if ((!colors || colors.remaining <= 1) && !p.spare && active <= 42)
        next = search(p, view, next, result);
    if (next == null || next === result.action) return;
    result.action = next;
    result.changed = true;
    result.hidden = result.routes?.get(next);
    if (result.hidden === undefined)
        result.risk = '没有确定三消，试探有风险。只取这张，等下一次提示。';
}
