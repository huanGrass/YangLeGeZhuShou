import {boltsNeeded} from './lightning.mjs';
// Verify the next natural clear independently of the beam's width and score.
// At four occupied slots there are at most three picks until the tray fills.
export function exits(view,memory) {
    const {cards,tray}=view;
    const room=7-tray.length;
    const held=new Uint8Array(18);
    for (const f of tray) held[f]++;
    const seen=new Map(), byFace=Array.from({length:18},()=>[]);
    for (const c of cards) {
        if (!c.face) continue;
        byFace[c.face].push(c);
        if (!c.reserve && memory?.slots.has(c.id)) seen.set(memory.slots.get(c.id),c.id);
    }
    // A missing blocker in a complete graph cannot be assumed removed.
    const blockers=new Map();
    for (const c of cards) {
        if (c.ready || !c.face) continue;
        const slot=c.reserve || memory?.partial || memory?.paid ? undefined : memory?.slots.get(c.id);
        const parents=slot===undefined ? c.parents :
            memory.shape.blockers[slot].filter(i=>memory.live[i]).map(i=>seen.get(i));
        if (parents.length && parents.length<room && !parents.includes(undefined))
            blockers.set(c.id,parents);
    }
    function available(c,a,b) {
        if (!c.face || c.id===a || c.id===b) return false;
        return c.ready || blockers.get(c.id)?.every(p=>p===a || p===b);
    }
    const routes=new Map();
    // A route using only current tops outranks one relying on a covered face.
    for (const a of cards) {
        if (!a.ready || !a.face || a.id===view.lastUndo) continue;
        if (held[a.face]===2) { routes.set(a.id,0); continue; }
        if (room<2) continue;
        let best=Infinity;
        held[a.face]++;
        for (const b of cards) {
            if (!available(b,a.id)) continue;
            const hidden=b.ready ? 0 : 1;
            if (held[b.face]===2) best=Math.min(best,hidden);
            else if (room===3 && hidden<best) {
                held[b.face]++;
                for (let f=1;f<held.length;f++) if (held[f]===2) {
                    for (const c of byFace[f]) if (available(c,a.id,b.id))
                        best=Math.min(best,hidden+Number(!c.ready));
                }
                held[b.face]--;
            }
            if (!best) break;
        }
        held[a.face]--;
        if (Number.isFinite(best)) routes.set(a.id,best);
    }
    return routes;
}

// On a complete ordinary board, count up to two known clears starting
// with this pick. A shared blocker only occupies one slot. Every member
// of a route, including its blockers, must have an observed face.
export function knownClears(view, memory, pick, goal) {
    const {tray,cards}=view;
    const start=cards.find(c=>c.id===pick);
    if (!start?.ready || pick===view.lastUndo) return 0;
    const held=new Uint8Array(18);
    for (const f of tray) held[f]++;
    const room=7-tray.length, limit=room+3*(goal-1);
    const paths=new Map(), faces=new Map();
    const groups=Array.from({length:18},()=>[]);
    const {slots,shape,live}=memory;
    for (const c of cards) {
        if (!c.face) continue;
        const path=new Set([c.id]);
        if (!c.ready) {
            const slot=slots.get(c.id);
            if (!c.reserve && slot===undefined) continue;
            const parents=c.reserve ? c.parents :
                shape.parents[slot].filter(j=>live[j]).map(j=>shape.sequence[j][0]);
            if (!parents.length || parents.some(id=>!paths.has(id))) continue;
            for (const id of parents) for (const p of paths.get(id)) path.add(p);
        }
        if (path.size>limit) continue;
        paths.set(c.id,path);
        faces.set(c.id,c.face);
        groups[c.face].push(path);
    }

    const first=[], routes=[];
    const fits=(path,capacity)=>path.size<capacity || (path.size===capacity && path.has(pick));
    function collect(face,index,need,path) {
        if (!need) {
            const route={face,path};
            if (fits(path,room)) first.push(route);
            routes.push(route);
            return;
        }
        const group=groups[face];
        for (let i=index;i<=group.length-need;i++) {
            const next=new Set(path);
            for (const id of group[i]) next.add(id);
            if (fits(next,limit)) collect(face,i+1,need-1,next);
        }
    }
    for (let f=1;f<groups.length;f++) collect(f,0,3-held[f],new Set());
    if (!first.length) return 0;
    if (goal===1) return 1;
    for (const a of first) for (const b of routes) {
        if (a===b) continue;
        let size=a.path.size;
        for (const id of b.path) if (!a.path.has(id)) size++;
        if (!a.path.has(pick) && !b.path.has(pick)) size++;
        if (size>limit) continue;
        // Two groups of the same face require six distinct copies.
        if (a.face===b.face) {
            let count=held[a.face];
            for (const id of a.path) if (faces.get(id)===a.face) count++;
            for (const id of b.path) if (!a.path.has(id) && faces.get(id)===a.face) count++;
            if (count<6) continue;
        }
        return 2;
    }
    return 1;
}

// On the second pick after undo, a new clear or a live timer can make
// the restored occurrence useful again. Other copies remain selectable.
export function guardReturnedPick(view, memory, id) {
    const {cards,tray}=view;
    const returned=cards.find(c=>c.ready && c.id===id);
    if (!returned || returned.gold>0 || tray.filter(f=>f===returned.face).length===2 ||
        !cards.some(c=>c.ready && c.id!==id)) return;
    if (tray.length>=4 && tray.length<7 && exits(view,memory).has(id)) return;
    view.lastUndo=id;
}

export function protect(view, memory, action, scores) {
    const {tray,items}=view;
    // Leave all ranking and item decisions to the original policy until
    // the observed budget is exhausted. A suggestion spends nothing.
    if (Object.values(items).some(Boolean) || tray.length<4 || tray.length>=7)
        return {action,checked:false};
    return {checked:true,...chooseExit(view,memory,action,scores)};
}

function chooseExit(view, memory, action, scores) {
    const {tray,cards}=view;
    // The final live lightning clears the tray before the capacity check.
    if (boltsNeeded(view)===1 && cards.some(c=>c.id===action && c.ready &&
        !c.reserve && c.face===17 && c.gold>0)) return {action};
    const routes=exits(view,memory);
    if (routes.size) {
        const best=Math.min(...routes.values());
        // Keep the original rank and tie-break among equally supported moves.
        let pick=null;
        for (let i=0;i<cards.length;i++) {
            const id=cards[i].id;
            if (routes.get(id)!==best) continue;
            if (id===action) { pick=i; break; }
            if (pick===null || (scores[i]??-Infinity)>(scores[pick]??-Infinity)) pick=i;
        }
        const next=cards[pick].id;
        return {action:next, routes, hidden:best, changed:next!==action};
    }
    // A fifth pick can explore, but keeping the beam's original choice
    // does not mean that a three-pick exit was found.
    if (typeof action==='string') return {action};
    if (tray.length===4 && typeof action==='number')
        return {action,risk:'没有确定三消。先试探一张，等新牌露出后再判断。'};
    return {action:null,risk:'底槽 '+tray.length+'/7，未找到能在满槽前完成的三消'};
}
