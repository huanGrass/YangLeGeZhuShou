import {TemplateRound} from './screen_template.mjs';
import {hasLightningEdge} from './screen_gold_memory.mjs';

// Both platforms normalize screenshots around the tray. Fit a single scale
// and translation to the entire playable surface, independent of face IDs,
// crop, DPI and the order in which the recognizer returned the cards.
function center(points) {
    const x=points.reduce((s,p)=>s+p[0],0)/points.length;
    const y=points.reduce((s,p)=>s+p[1],0)/points.length;
    const spread=points.reduce((s,p)=>s+(p[0]-x)**2+(p[1]-y)**2,0);
    return {x,y,spread};
}

function fit(map,view,visible) {
    const {layout,mode,colors}=map;
    const tops=layout.filter(p=>!p[3].length);
    if(tops.length!==visible.length || visible.length<2)return null;
    const src=center(tops), dst=center(visible.map(c=>[c.x,c.y]));
    const unit=Math.sqrt(dst.spread/src.spread);
    if(!Number.isFinite(unit) || Math.abs(8*unit-view.pitch)>.04*view.pitch)return null;
    const slots=layout.map(([x,y,blind,parents])=>
        [dst.x+(x-src.x)*unit,dst.y+(y-src.y)*unit,blind,parents]);
    const round=new TemplateRound(slots,view.pitch);
    // project requires exactly one observed top at every predicted site.
    const frame=round.project(view);
    if(!frame || frame.view.cards.some(c=>!c.parents.length &&
        ((c.marked && !colors.includes(c.slot)) ||
         ((c.face===17 || hasLightningEdge(c)) && mode!=='gold'))))
        return null;
    return round;
}

// Recheck optional metadata here too. A checkpoint may predate this field,
// come from an older client, or disagree with the restored template.
export function templateSupply(original,size){
    const {supply,cloud,world}=original??{};
    const pairs=supply?.quotas,mode=cloud?.mode;
    if(!['ordinary','gold','color'].includes(mode) || !Number.isInteger(size) || size>320 ||
       !Array.isArray(pairs) || pairs.length>16)return null;
    let regular=0,rotating=0;
    for(const pair of pairs){
        if(!Array.isArray(pair) || pair.length!==2 || !pair.every(Number.isInteger))return null;
        const [total,change]=pair;
        if(total<=0 || total>size || total%3 || change<0 || change>total)return null;
        regular+=total;
        rotating+=change;
    }
    if(rotating!==(world?.colors?.length??0) || (rotating>0)!==(mode==='color'))return null;
    const bolts=supply.lightning;
    if(mode!=='gold')return !bolts && regular===size?supply:null;
    if(!Array.isArray(bolts?.fixed) || !Number.isInteger(bolts.random) || bolts.random<0 ||
       !Number.isInteger(bolts.goal) || bolts.goal<1 || bolts.fixed.length>size ||
       !bolts.fixed.every(i=>Number.isInteger(i)&&i>=0&&i<size) ||
       new Set(bolts.fixed).size!==bolts.fixed.length)return null;
    const gold=bolts.fixed.length+bolts.random;
    return (cloud.lightningGoal==null || cloud.lightningGoal===bolts.goal) &&
        regular+gold===size && gold>=bolts.goal && gold%3===0 &&
        gold-bolts.goal===cloud.lightningAllowance?supply:null;
}

// Maximum unseen copies of each symbol, independently. Match lower
// bounds to anonymous capacities in descending order. Moving a symbol
// up the list shifts the intervening symbols down one slot. A lower
// bound too large for the next slot prevents crossing that boundary.
// The maxima are alternatives and must never be dealt as a single bag.
export function unseenLimits(view,cleared,supply){
    const pairs=supply?.quotas;
    if(!pairs?.length || supply.lightning || pairs.some(([,r])=>r))return null;
    const lower=Array.from({length:18},(_,i)=>cleared[i]??0);
    if(lower.reduce((a,b)=>a+b,view.active)!==pairs.reduce((n,[k])=>n+k,0))return null;
    for(const f of view.tray)lower[f]++;
    for(const c of view.cards)if(c.face && !c.forecast)lower[c.face]++;
    if(lower[0] || lower[17])return null;
    const faces=Array.from({length:16},(_,i)=>i+1).sort((a,b)=>lower[b]-lower[a]);
    const sizes=pairs.map(([n])=>n).sort((a,b)=>b-a);
    const limit=new Uint16Array(18);
    let highest=sizes[0];
    for(const [i,f] of faces.entries()){
        const n=sizes[i]??0;
        if(lower[f]>n)return null;
        if(i && lower[faces[i-1]]>n)highest=n;
        limit[f]=highest-lower[f];
    }
    return limit;
}

export function attachCloud(history,view) {
    if(view.tray.length || view.cards.some(c=>c.reserve) || view.spent?.length)return false;
    const maps=host('cloud','');
    if(!maps)return false;
    const visible=view.cards.filter(c=>!c.parents.length);
    let match;
    for(const kind of ['daily','world']){
        const map=maps[kind];
        const round=fit(map,view,visible);
        if(!round)continue;
        if(match)return false;
        match={kind,round,map};
    }
    if(!match)return false;
    const {kind,round,map}=match;
    // A checkpoint can resume this exact template. Never replace the
    // independently learned manual-v1 file with a downloaded layout.
    const cloud={kind,date:maps.date,mode:map.mode};
    if(map.mode==='ordinary' && map.reviewV1)cloud.reviewV1=map.reviewV1;
    if(map.mode==='gold'){
        cloud.lightningAllowance=map.lightningAllowance;
        // The target is a game rule even when optional quota sampling is off.
        const goal=map.supply?.lightning?.goal??map.lightningGoal;
        if(Number.isInteger(goal) && goal>0 && goal<=map.layout.length)cloud.lightningGoal=goal;
    }
    history.original={version:1,rounds:1,anchor:history.anchor,layout:round.slots,
        world:{colors:map.colors},cloud};
    // Keep these layout constraints in the checkpoint, separate from the
    // small status object returned to the overlay on every frame.
    if(map.supply)history.original.supply=map.supply;
    history.round=round;
    history.known=round.slots.length;
    history.covered=0;
    history.prior=1;
    return true;
}
