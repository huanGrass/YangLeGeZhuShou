function generator(seed) {
    return () => {
        seed = (Math.imul(1664525, seed) + 1013904223) >>> 0;
        return seed / 4294967296;
    };
}

function shuffle(values, draw) {
    for (let i = values.length - 1; i > 0; i--) {
        const j = Math.floor(draw() * (i + 1));
        [values[i], values[j]] = [values[j], values[i]];
    }
}

// At most 66 cards remain when comparing exits. Given the observed
// counts, each allocation of the anonymous quotas has weight proportional
// to 1 / product(unseen[f]!). That factorial range fits in a double.
// Memoize by remaining quota slots, taking just one branch per equal size.
export function remainingDeck(active, seen, cleared, supply) {
    if (!supply || !cleared || active > 66 || supply.quotas.some(([,r]) => r)) return;
    const sizes = supply.quotas.map(([n]) => n);
    while (sizes.length < 16) sizes.push(0);
    sizes.sort((a,b) => b-a);
    const bolts = supply.lightning;
    const gold = bolts ? bolts.fixed.length + bolts.random : 0;
    const used = Array.from(seen, (count,i) => count + (cleared[i] ?? 0));
    if (used[0] || used[17] > gold ||
        sizes.reduce((a,b) => a+b, gold) !== cleared.reduce((a,b) => a+b, active)) return;
    const order = Array.from({length:16}, (_,i) => i+1).sort((a,b) => used[b]-used[a]);
    if (order.some((f,i) => used[f] > sizes[i])) return;
    const weight = [1];
    for (let n = 1; n <= active; ++n) weight[n] = weight[n-1]/n;
    const memo = new Map([[0,{total:1}]]);
    function build(i, mask) {
        if (memo.has(mask)) return memo.get(mask);
        const choices = [], f = order[i];
        let total = 0, last = -1;
        for (let j = 0; j < 16; ++j) {
            const bit = 1 << j;
            if (!(mask & bit) || last === sizes[j]) continue;
            last = sizes[j];
            const n = last - used[f];
            if (n < 0) break;
            if (n > active) continue;
            const next = build(i+1, mask^bit);
            if (!next.total) continue;
            total += weight[n]*next.total;
            choices.push({n,next,total});
        }
        const node = {choices,total};
        memo.set(mask,node);
        return node;
    }
    const root = build(0, (1 << 16)-1);
    if (!root.total) return;
    return draw => {
        const bag = new Uint16Array(18);
        bag[17] = gold - used[17];
        let node = root;
        for (const f of order) {
            const x = draw()*node.total;
            const step = node.choices.find(c => x < c.total) ?? node.choices.at(-1);
            bag[f] = step.n;
            node = step.next;
        }
        return bag;
    };
}

// Geometry is the player's estimate after the random payout. Only the real
// tray, recognized symbols, and visible legal actions constrain a sample.
export function frontier(view, memory, remaining, spare=0) {
    if (!remaining) return null;
    const bag = remaining.slice(), held = new Uint8Array(bag.length);
    for (const f of view.tray) { held[f]++; bag[f]--; }
    const slots = [], bySlot = new Map(), byToken = new Map();
    for (let i = 0; i < memory.live.length; i++) if (memory.live[i]) {
        bySlot.set(i, slots.length);
        slots.push(i);
    }
    for (const c of view.cards) {
        const i = c.reserve ? slots.length : bySlot.get(memory.slots.get(c.id));
        if (i === undefined) return null;
        if (c.reserve) slots.push(null);
        byToken.set(c.id, i);
        if (c.face) bag[c.face]--;
    }
    if (new Set(byToken.values()).size !== byToken.size || bag.some(x => x < 0)) return null;
    const cards = slots.map(() => null);
    for (const c of view.cards) cards[byToken.get(c.id)] = c;
    const parents = slots.map((s, i) => {
        const c = cards[i];
        if (c?.ready) return [];
        const seen = c ? c.parents.map(id => byToken.get(id)) : [];
        if (s === null) return seen;
        const estimated = memory.shape.blockers[s].filter(p => bySlot.has(p)).map(p => bySlot.get(p));
        // Between two currently visible tiles the observed edge is authoritative.
        return c ? [...new Set([...seen, ...estimated.filter(p => !cards[p])])] : estimated;
    });
    const missing = slots.length + view.tray.length - view.active;
    const unseen = cards.flatMap((c, i) => c === null ? [i] : []);
    if (missing < 0 || missing > unseen.length) return null;
    if (bag.reduce((a,b) => a+b, 0)+spare !== cards.filter(c => !c?.face).length - missing) return null;
    return {cards, parents, byToken, unseen, missing, held, bag, spare, load:view.tray.length};
}

export function drawFrontier(root, sample, flat = false) {
    const random = generator(Math.imul(sample + 1, 2654435761) >>> 0);
    const order = root.unseen.slice();
    shuffle(order, random);
    const gone = new Set(), hidden = new Set(order);
    // An unseen tile may not appear as playable in the current observation.
    // Remove such a ghost or discard the sample if its budget is exhausted.
    while (true) {
        let changed = false;
        for (const i of hidden) if (root.parents[i].every(p => gone.has(p))) {
            gone.add(i); hidden.delete(i); changed = true;
        }
        if (gone.size > root.missing) return null;
        if (!changed) break;
    }
    for (const i of order) {
        if (gone.size === root.missing) break;
        gone.add(i);
    }
    const count = root.cards.length;
    const children = Array.from({length:count}, () => []);
    const blockers = new Uint16Array(count), ready = [], unknown = [];
    const faces = root.cards.map(c => c?.face || 0);
    for (let i = 0; i < count; i++) if (!gone.has(i)) {
        const parents = root.parents[i].filter(p => !gone.has(p));
        if ((!parents.length) !== Boolean(root.cards[i]?.ready)) return null;
        blockers[i] = parents.length;
        for (const p of parents) children[p].push(i);
        if (!parents.length) ready.push(i);
        if (!faces[i]) unknown.push(i);
    }
    const height = new Uint16Array(count).fill(1), indegree = blockers.slice(), orderLive = ready.slice();
    for (let j = 0; j < orderLive.length; j++) {
        for (const child of children[orderLive[j]]) if (!--indegree[child]) orderLive.push(child);
    }
    if (orderLive.length !== count - gone.size) return null;
    for (let j = orderLive.length - 1; j >= 0; j--) {
        const i = orderLive[j];
        for (const child of children[i]) height[i] = Math.max(height[i], height[child]+1);
    }
    // When only the residues modulo three are known, assign the spare
    // triples before permuting the bag. Never change the shared counts.
    let counts = root.bag;
    if (root.spare) {
        const draw = generator(Math.imul(sample + 432, 2654435761));
        if (root.deck) counts = root.deck(draw);
        else {
            counts = root.bag.slice();
            for (let n=0; n<root.spare; n+=3) counts[1+Math.floor(draw()*16)]+=3;
        }
    }
    const bag = [];
    for (let f = 1; f < counts.length; f++) for (let n = 0; n < counts[f]; n++) bag.push(f);
    if (bag.length !== unknown.length) return null;
    if (flat && bag.length) {
        // Ablation deliberately discards relative frequencies among possible types.
        const kinds = [...new Set(bag)];
        for (let j = 0; j < bag.length; j++) bag[j] = kinds[Math.floor(random()*kinds.length)];
    } else shuffle(bag, random);
    const drawn = faces.slice();
    unknown.forEach((i,j) => { drawn[i] = bag[j]; });
    const game = {faces, ready, children, height, blockers, held:root.held, load:root.load,
        tokens:orderLive.map(i => root.cards[i]?.id ?? 0)};
    return {game, drawn};
}
