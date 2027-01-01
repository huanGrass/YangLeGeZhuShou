import {frontier,drawFrontier,remainingDeck} from './gold_frontier.mjs';

// Optimistic reachability of a handful of triples on ONE imaginary deal.
// 1 is a witness, -1 exhausts the selected branches, 0 is a budget cutoff.
// The original fast policy follows only the first available triple. Its
// negative vote is a heuristic, since identical faces can free different tiles.
export function reachableTriples(world,greedy=false) {
    const {game,drawn}=world;
    const held=game.held.slice(), blocked=game.blockers.slice(), ready=game.ready.slice();
    let load=game.load, budget;
    function take(pos,need) {
        const i=ready[pos], f=drawn[i], prev=held[f], n=ready.length;
        ready[pos]=ready[n-1];
        ready.pop();
        for(const j of game.children[i]) if(!--blocked[j]) ready.push(j);
        const change=prev===2?-2:1;
        load+=change;
        held[f]=(prev+1)%3;
        const answer=search(need-Number(prev===2));
        held[f]=prev;
        load-=change;
        for(const j of game.children[i]) blocked[j]++;
        ready.length=n;
        ready[n-1]=ready[pos];
        ready[pos]=i;
        return answer;
    }
    function search(need) {
        if(need<=0) return 1;
        if(--budget<0) return 0;
        if(greedy) {
            for(let j=0;j<ready.length;j++) if(held[drawn[ready[j]]]===2) return take(j,need);
        }
        let leaves=0;
        for(let priority=greedy?1:2;priority>=(load===6?2:0);priority--) for(let j=0;j<ready.length;j++) {
            const i=ready[j], f=drawn[i];
            if(held[f]!==priority) continue;
            if(!game.children[i].length) {
                if(leaves&(1<<f)) continue;
                leaves|=1<<f;
            }
            const result=take(j,need);
            if(result!==-1) return result;
        }
        return -1;
    }
    return (index,need,limit)=>{
        budget=limit;
        const pos=ready.indexOf(index);
        if(pos<0 || (load===6 && held[drawn[index]]!==2)) return -1;
        return take(pos,need);
    };
}

// Compare only the first moves the tray guard allows. Each candidate gets
// the same hypothetical distribution of unknown faces and payout holes.
// A successful search on a sample is a vote, never a verified route.
export function compareExits(v,mem,result,scores,supply,cleared) {
    const {cards,tray,items,active,lastUndo}=v;
    const paid=mem.paid;
    if(active>66 || active<=12 || active%3 || items.revive || items.move_out ||
        (!paid && items.shuffle) || tray.length<(paid?2:3) || tray.length>=6 ||
        typeof result.action!=='number') return;
    const ref=cards.find(c=>c.id===result.action);
    if(!ref?.ready || tray.filter(f=>f===ref.face).length===2) return;

    const seen=new Int16Array(18);
    for(const f of tray) seen[f]++;
    for(const c of cards) if(c.face) seen[c.face]++;
    const known=seen.reduce((n,k)=>n+k,0);
    // Leave small, nearly revealed endings to the exact search.
    if(known>=active || (!paid && active<=24 && active-known<=8)) return;
    // Cleared sets remove a multiple of three of each face. Round up the
    // observed counts to get the minimum stock, not an assumed deal.
    const stock=seen.map(k=>3*Math.ceil(k/3));
    const spare=active-stock.reduce((n,k)=>n+k,0);
    if(spare<0) return;
    const root=frontier(v,mem,stock,spare);
    if(!root) return;
    const picks=cards.map((c,i)=>i).filter(i=>{
        const c=cards[i];
        return c.ready && c.id!==ref.id && c.id!==lastUndo &&
            (!result.routes || result.routes.get(c.id)===result.hidden);
    }).sort((a,b)=>(scores[b]??-Infinity)-(scores[a]??-Infinity)).slice(0,5);
    if(!picks.length) return;
    const indices=picks.map(i=>root.byToken.get(cards[i].id));
    const current=root.byToken.get(ref.id),votes=picks.map(()=>0);
    // This last check only follows picks. With a shuffle still available
    // after a payout, keep the existing broad stress test for that case.
    // The earlier native comparison models the shuffle and its inventory.
    if(spare && !items.shuffle && supply && !cards.some(c=>c.forecast))
        root.deck=remainingDeck(active,seen,cleared,supply);
    const samples=18,need=paid?4:3;
    const margin=paid ? .22 : .18;
    let valid=0;
    for(let i=0;i<samples;i++) {
        const world=drawFrontier(root,i);
        if(!world) continue;
        const solve=reachableTriples(world,true);
        const base=solve(current,need,80);
        if(!base) continue;
        valid++;
        for(let j=0;j<picks.length;j++) {
            const alt=solve(indices[j],need,80);
            if(alt===-base) votes[j]+=alt;
        }
        // Even unanimous remaining samples cannot reverse this decision.
        if(Math.max(...votes)+samples-i-1<Math.max(2,valid*margin)) return;
    }
    const best=Math.max(...votes);
    if(valid<6 || best<Math.max(2,valid*margin)) return;
    // Signed votes measure the difference from the original route.
    const compared=Array(cards.length).fill(null);
    compared[cards.indexOf(ref)]=0;
    picks.forEach((index,j)=>{compared[index]=votes[j];});
    result.exitScores=compared;
    result.action=cards[picks[votes.indexOf(best)]].id;
    result.changed=true;
}

export function escapePick(v,mem,stock,action,opt,report=null) {
    if(!stock || typeof action!=='number' || v.tray.length<(opt.low??4) || v.tray.length>=6) return action;
    const stage=v.items.revive ? 4 : v.items.move_out ? 2 : v.items.shuffle ? 1 : 0;
    if(stage && !((opt.stages??(opt.before?1:0)) & stage)) return action;
    const root=frontier(v,mem,stock);
    if(!root || root.missing || !root.bag.some(Boolean)) return action;
    const ref=root.byToken.get(action);
    if(root.held[root.cards[ref].face]===2 && !opt.delay) return action;
    const depth=mem.pressure(v);
    const picks=v.cards.map((c,i)=>({c,score:depth[i]+2*root.held[c.face]}))
        .filter(({c})=>c.ready && c.id!==action && c.id!==v.lastUndo)
        .sort((a,b)=>b.score-a.score).slice(0,opt.candidates??4).map(({c})=>root.byToken.get(c.id));
    if(!picks.length) return action;
    const scores=picks.map(()=>0), need=Math.min(v.active/3,opt.escape);
    for(let i=0;i<(opt.samples??12);i++) {
        const world=drawFrontier(root,i);
        if(!world) continue;
        const solve=reachableTriples(world,!opt.branch);
        const base=solve(ref,need,180);
        if(!base) continue;
        for(let j=0;j<picks.length;j++) {
            const alternative=solve(picks[j],need,180);
            if(alternative===-base) scores[j]+=alternative;
        }
    }
    const best=Math.max(...scores);
    if(best<(opt.votes??2))return action;
    if(report){
        const compared=new Map(picks.map((index,j)=>[root.cards[index].id,scores[j]]));
        compared.set(action,0);
        report(v.cards.map(c=>compared.get(c.id)??null),'escape');
    }
    return root.cards[picks[scores.indexOf(best)]].id;
}
