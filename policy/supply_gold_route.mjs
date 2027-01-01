import {boltsNeeded} from './lightning.mjs';
// Use connected components of the observed overlap graph. Ignore live status
// here: a stack does not become a peripheral pile when its bridge is cleared.
const regions=new WeakMap();
// Small or disconnected partial graphs have insufficient evidence to
// distinguish the main region from a separate supply of spare tiles.
function regionWeights(shape) {
    if(regions.has(shape))return regions.get(shape);
    const parents=shape.parents??[], seen=new Uint8Array(parents.length);
    const sizes=new Uint32Array(parents.length);
    let largest=0;
    for(let i=0;i<parents.length;i++){
        if(seen[i])continue;
        const group=[i];
        seen[i]=1;
        for(let k=0;k<group.length;k++){
            const j=group[k];
            for(const p of [...parents[j],...shape.children[j]])if(!seen[p]){
                seen[p]=1;
                group.push(p);
            }
        }
        for(const j of group)sizes[j]=group.length;
        largest=Math.max(largest,group.length);
    }
    const weights=Float64Array.from(sizes,n=>largest<24?0:
        n>=largest*.5?1:n<=Math.min(24,largest*.25)?-1:0);
    regions.set(shape,weights);
    return weights;
}

// An unobserved copy is neutral. Avoid confusing the card being picked with
// one of the cards the random reward can still remove.
export function rewardEstimate(v,memory) {
    const region=regionWeights(memory.shape);
    const counts=new Uint16Array(18), balance=new Float64Array(18);
    const places=v.cards.map(c=>{
        if(c.reserve||!c.face||c.forecast)return 0;
        const slot=memory.slots.get(c.id);
        const place=c.blind||memory.shape.sequence?.[slot]?.[2]===2?-.25:(region[slot]??0);
        balance[c.face]+=place;
        counts[c.face]++;
        return place;
    });
    // Smooth with two neutral copies so an isolated observation cannot
    // dominate the route. Location is an estimate, never a guaranteed draw.
    const faceValue=(f,removed=0,weight=0)=>
        (balance[f]-weight)/(2+counts[f]-removed);
    return {places,faceValue};
}

// Short public search to reach the final gold before spending another item.
// Use only the observed faces, visible timers and known overlap graph. A
// hidden blocker makes a route unavailable until it can actually be seen.
export function routeToBonus(v,memory,plan,report=null) {
    const need=boltsNeeded(v), cards=v.cards, n=cards.length;
    if(need<1 || need>(plan.need??2) || v.tray.length>=7 || n>96) return null;
    const gold=cards.map(c=>!c.reserve && (c.gold>0 ||
        (!c.ready && c.face===17 && v.items.shuffle && c.id!==v.lastUndo)));
    if(gold.filter(Boolean).length<need) return null;
    const bySlot=new Map(),byToken=new Map();
    for(let i=0;i<n;i++) {
        byToken.set(cards[i].id,i);
        if(!cards[i].reserve) bySlot.set(memory.slots.get(cards[i].id),i);
    }
    const bits=cards.map((_,i)=>1n<<BigInt(i)), parents=cards.map((c,i)=>{
        if(!c.face) return null;
        if(c.ready) return 0n;
        const s=memory.slots.get(c.id);
        if(!c.reserve && !memory.partial && s===undefined) return null;
        const pp=c.reserve || memory.partial ? c.parents.map(j=>byToken.get(j)):
            memory.shape.blockers[s].filter(j=>memory.live[j]).map(j=>bySlot.get(j));
        if(!pp.length || pp.some(j=>j===undefined || !cards[j].face)) return null;
        return pp.reduce((a,j)=>a|bits[j],0n);
    });
    const targets=cards.map((_,i)=>i).filter(i=>gold[i] && parents[i]!=null);
    if(targets.length<need) return null;
    const depth=memory.pressure(v).map((x,i)=>x+2*Math.sqrt(memory.shape.work[memory.slots.get(cards[i].id)]??0));
    const quality=rewardEstimate(v,memory);
    const {match,source}=rewardWeights;
    const copies=Array.from({length:18},()=>[]);
    cards.forEach((c,i)=>{
        if(c.face && !c.reserve && !c.forecast)copies[c.face].push(i);
    });
    const held=new Uint8Array(18);
    for(const f of v.tray) held[f]++;
    let states=[{mask:0n,held,load:v.tray.length,ticks:cards.map(c=>c.gold||0),count:0,value:0,first:null}];
    let chosen=null, best=-Infinity;
    const byFirst=report ? Array(n).fill(null) : null;
    const limit=plan.steps??6, width=plan.width??18;
    for(let step=0;step<limit && states.length;step++) {
        const next=new Map();
        for(const s of states) for(let i=0;i<n;i++) {
            const c=cards[i],f=c.face;
            if(parents[i]===null || (bits[i]&s.mask) || (parents[i]&~s.mask) || (!step && c.id===v.lastUndo)) continue;
            const mask=s.mask|bits[i], count=s.count+Number(s.ticks[i]>0);
            const load=s.load+(s.held[f]===2?-2:1);
            // A natural triple is reflected in load. A live final tile
            // pays out on this move, including when it occupies slot seven.
            if(load>=7 && (count!==need || (!v.items.revive &&
                !(need===1 && c.gold>0)))) continue;
            const first=s.first??c.id;
            const hand=s.held.slice();
            hand[f]=(hand[f]+1)%3;
            const value=s.value+depth[i]*(plan.depth??.28)-(plan.tax??1.5)
                +source*quality.places[i];
            if(count===need) {
                let score=value;
                for(let face=1;face<hand.length;face++)if(hand[face]){
                    let taken=0,weight=0;
                    for(const j of copies[face])if(bits[j]&mask){
                        taken++;weight+=quality.places[j];
                    }
                    const missing=3-hand[face];
                    score+=(plan.unique??3)+match*missing*quality.faceValue(face,taken,weight);
                }
                if(byFirst) {
                    const index=byToken.get(first);
                    if(byFirst[index]===null || score>byFirst[index])byFirst[index]=score;
                }
                if(score>best) {chosen=first;best=score;}
                continue;
            }
            let potential=count,progress=0;
            const ticks=s.ticks.slice();
            for(const j of targets) if(!(bits[j]&mask)) {
                if(ticks[j]) ticks[j]--;
                else if((parents[j]&~s.mask) && !(parents[j]&~mask)) ticks[j]=4;
                if(ticks[j] || (parents[j]&~mask)) {
                    potential++;
                    if(ticks[j]) progress+=3;
                    if(parents[j]&bits[i]) progress+=1;
                }
            }
            if(potential<need || count+limit-step-1<need) continue;
            const score=10*count+progress+value-1.5*load;
            // Same picks can leave different time on a gold card.
            const key=mask.toString(36)+'/'+targets.map(j=>ticks[j]).join('');
            if(!next.has(key) || next.get(key).score<score)
                next.set(key,{mask,held:hand,load,ticks,count,value,score,first});
        }
        states=[...next.values()].sort((a,b)=>b.score-a.score).slice(0,width);
        if(chosen!==null && plan.fast) break;
    }
    if(chosen!==null)report?.(byFirst,'bonus');
    return chosen;
}

// Relative importance of the expected matches and the tile being picked.
export const rewardWeights={match:.8,source:.55};
