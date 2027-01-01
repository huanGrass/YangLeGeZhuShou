import {branchPlans,ordinaryPlans,profiles,twinPlans} from './review_profiles.mjs';
import {knownClears} from './tray_routes.mjs';
import {unseenLimits} from './cloud_map.mjs';

// Compare visible first picks on the same possible continuations.
// Geometry and anonymous supply constraints are distinct from observed
// faces. A fixed timer in the archive is never a selectable card.
const layouts=new WeakMap(), recent=new WeakMap(), pileTypes=new WeakMap();
const plans=new WeakMap(), lastMoveReviews=new WeakMap(), trayReviews=new WeakMap();
// Layout and word offsets mirror native/mapped/engine.hpp. The state holds
// up to six reserve entries after the board, regardless of its size.
const maxSlots=320, routeStart=246, header=64, present=256, rotating=512, selectable=1024;
// Give items separate codes. A reserve card may already have a negative ID.
const items=['revive','move_out','undo','shuffle'], itemBase=-101;

// The loose top can join independent piles. Their bottom rows can split a
// single pile. Inspect the immediate blocking edges between these extremes.
// The two high bits mark template membership only, even on a covered slot.
const mainPile=1<<16,sidePile=1<<17;
function inspectPiles({sequence,parents,children}){
    const n=sequence.length;
    const depth=new Uint16Array(n), height=new Uint16Array(n);
    for(let i=0;i<n;i++){
        for(const j of parents[i])depth[i]=Math.max(depth[i],depth[j]+1);
    }
    for(let i=n-1;i>=0;i--){
        for(const j of children[i])height[i]=Math.max(height[i],height[j]+1);
    }
    function groups(top,bottom){
        const core=new Set(),result=[];
        for(let i=0;i<n;i++){
            if(sequence[i][2]!==2 && depth[i]>=top && height[i]>=bottom)core.add(i);
        }
        for(const start of core){
            const pending=[start],members=[];
            let junctions=0;
            while(pending.length){
                const i=pending.pop();
                if(!core.delete(i))continue;
                members.push(i);
                if(parents[i].length>=2 && children[i].length>=2)junctions++;
                for(const j of parents[i])if(core.has(j))pending.push(j);
                for(const j of children[i])if(core.has(j))pending.push(j);
            }
            // Thin columns cannot sustain a separate opening.
            if(members.length<20 || junctions<6)return [];
            result.push(members);
        }
        return result;
    }
    if(groups(6,5).length===2)return {plans:twinPlans};
    // Keep more of the shared cover when looking for a dominant pile.
    // Several towers under that cover are one group at this depth.
    if(n>165){
        const cover=members=>{
            // Visiting a shared ancestor more than once overstates the
            // effort needed to expose adjacent stacks.
            const all=new Set(members);
            for(const i of all)for(const j of parents[i])all.add(j);
            return all;
        };
        const piles=groups(3,4);
        const label=(kept,first,pairedCover=false)=>{
            const markers=new Int32Array(n);
            for(const i of kept)markers[i]=mainPile;
            for(const i of first)markers[i]=sidePile;
            return {plans:branchPlans,markers,pairedCover};
        };
        // Four equal cores can form two independent pairs at the surface.
        // Each tower must have one top that opens several positions on its
        // own. Keep the other pair intact while working through the first.
        if(piles.length===4 && piles.every(g=>g.length===piles[0].length)){
            const tops=piles.map(g=>[...cover(g)].filter(i=>depth[i]===0));
            const partner=tops.map(group=>{
                const adjacent=tops.filter(other=>other!==group && group.some(i=>other.includes(i)));
                if(adjacent.length!==1 || group.length<3)return -1;
                const own=group.filter(i=>!adjacent[0].includes(i));
                if(own.length!==1 || children[own[0]].filter(i=>parents[i].length===1).length<2)return -1;
                return tops.indexOf(adjacent[0]);
            });
            if(partner.every(k=>k>=0)){
                const first=piles.filter((_,k)=>k===0 || k===partner[0]);
                return label(piles.filter(g=>!first.includes(g)).flat(),first.flat(),true);
            }
        }
        const total=piles.reduce((sum,g)=>sum+g.length,0);
        const main=piles.find(g=>2*g.length>total);
        if(main && piles.length>1){
            const sides=piles.filter(g=>g!==main).flat();
            // The smaller cores must also cost less to expose and leave
            // more than one way into the bottom rows.
            if(cover(main).size>cover(sides).size && sides.filter(i=>height[i]===4).length>=2)
                return label(main,sides);
        }
    }
    return {plans:ordinaryPlans};
}

function pileLayout(shape){
    if(!pileTypes.has(shape))pileTypes.set(shape,inspectPiles(shape));
    return pileTypes.get(shape);
}

export function plansFor(shape){
    return pileLayout(shape).plans;
}

export function interlockedPiles(shape){
    return plansFor(shape)===twinPlans;
}

// On a fitted template the tray pitch can differ slightly from the
// spacing of the tiles. Recover the common eighth-tile unit only if all
// coordinates agree and the scale stays within the template tolerance.
function fittedPitch(slots,pitch){
    let span=0,steps=0;
    for(let axis=0;axis<2;axis++){
        const values=[...new Set(slots.map(q=>q[axis]))].sort((a,b)=>a-b);
        for(let i=1;i<values.length;i++){
            const d=values[i]-values[i-1], k=Math.round(d*8/pitch);
            if(k<1 || k>10)continue;
            span+=d;
            steps+=k;
        }
    }
    const unit=span/steps;
    if(!Number.isFinite(unit) || Math.abs(8*unit-pitch)>.04*pitch)return pitch;
    for(const slot of slots)for(let axis=0;axis<2;axis++){
        const delta=(slot[axis]-slots[0][axis])/unit;
        if(Math.abs(delta-Math.round(delta))>1e-5)return pitch;
    }
    return 8*unit;
}

// A stable lookup key, not a date or a face ID. The same template may be
// fitted at different pixel scales or origins, including after a resume.
export function layoutKey(slots,pitch){
    const unit=fittedPitch(slots,pitch)/8;
    const [x,y]=slots[0];
    let a=0x811c9dc5,b=0x9e3779b9;
    const mix=value=>{
        a=Math.imul(a^value,16777619);
        b=Math.imul(b+value,0x85ebca6b)^(b>>>13);
    };
    for(const [u,v,blind,above] of slots){
        const dx=(u-x)/unit,dy=(v-y)/unit;
        if(!(Math.abs(dx-Math.round(dx))<1e-5 && Math.abs(dy-Math.round(dy))<1e-5))return null;
        mix(Math.round(dx));mix(Math.round(dy));mix(+blind);mix(above.length);
        for(const i of above)mix(i);
    }
    return [slots.length,a>>>0,b>>>0].join('-');
}

// Only an exact layout match can override the structural default. A deep
// opening is never allowed on an unrelated board, even with a stale file.
export function ordinaryPlan(session){
    const slots=session.round.slots;
    if(plans.has(session.round))return plans.get(session.round);
    const options=plansFor(session.base.memory.shape);
    const hint=session.reviewV1;
    let plan=options[0];
    if(hint || profiles.size){
        const key=layoutKey(slots,session.pitch);
        if(key && hint?.layout===key && options.includes(hint.plan))plan=hint.plan;
        else if(key && options.includes(profiles.get(key)))plan=profiles.get(key);
    }
    plans.set(session.round,plan);
    return plan;
}

// Check only immediately selectable faces. At five occupied slots a
// triple must use a held card. At six it needs a held pair. The native
// search still checks longer, guaranteed routes before spending an item.
export function needsReview(v,active){
    const n=v.tray.length,t=v.items;
    if(n<4 || n>6 || active<21 || active>165 ||
       !(t.move_out || t.revive || t.shuffle || (t.undo && v.undo!=null)))return false;
    let singles=0,pairs=0;
    for(const f of v.tray){
        const bit=1<<f;
        pairs|=singles&bit;
        singles|=bit;
    }
    const allowed=n===6?pairs:n===5?singles:-1;
    if(!allowed)return true;
    for(const c of v.cards){
        if(c.forecast || !c.ready || !c.face)continue;
        const bit=1<<c.face;
        if(bit & pairs & allowed)return false;
        pairs|=singles&bit;
        singles|=bit;
    }
    return true;
}

function geometry(slots,pitch,interlocked,supply){
    const cached=layouts.get(slots);
    if(cached?.pitch===pitch && cached.interlocked===interlocked && cached.supply===supply)return cached.data;
    const scale=interlocked?fittedPitch(slots,pitch):pitch;
    const [x,y]=slots[0],words=[slots.length];
    for(const [u,v,blind,above] of slots){
        words.push(Math.round((u-x)*8/scale),Math.round((v-y)*8/scale),
            Number(blind),above.length,...above);
    }
    if(supply){
        const {quotas,lightning}=supply;
        const fixed=lightning?.fixed??[];
        words.push(quotas.length,lightning?.random??0,fixed.length);
        for(const [total,change] of quotas)words.push(total,change);
        words.push(...fixed);
    }
    const data=new Int32Array(words);
    layouts.set(slots,{pitch,interlocked,supply,data});
    return data;
}

// A column key is an absolute screen position in tile widths. Remember
// all three even when a later capture shows only one surviving stack.
export function rememberColumns(session){
    if(session.columns.size===3)
        session.reserveOrder=[...session.columns.keys()].sort((a,b)=>a-b);
}

// A reserve pick over an identical card can leave every top unchanged.
// Prefer a matching blind top that disappears, or one whose successor
// shifts visibly. Both known reserve copies remain available for the clear.
function slidesAfterPick(session,i){
    const {shape,live}=session.base.memory;
    if(shape.children[i].length!==1)return false;
    const [j]=shape.children[i],layout=session.round?.slots;
    const a=layout?.[i],b=layout?.[j];
    if(!a?.[2] || !b?.[2] || !live[j] || !b[3].includes(i) ||
       b[3].some(p=>p!==i && live[p]))return false;
    const dx=Math.abs(a[0]-b[0])/session.pitch,dy=Math.abs(a[1]-b[1])/session.pitch;
    return Math.abs(Math.max(dx,dy)-1/8)<.02 && Math.min(dx,dy)<.02;
}

// Some blind piles end with two cards at exactly the same coordinates.
// If the next face repeats, the tray alone cannot distinguish this pick
// from an identical reserve top. Prefer a visible change of the same face.
function stationaryAlternative(session,v,pick,eligible){
    if(!session.mappedOrdinary || !session.round?.slots)return pick;
    const {slots,shape,live}=session.base.memory;
    const i=slots.get(pick),layout=session.round.slots,a=layout[i];
    if(!a?.[2] || !live[i] || shape.children[i].length!==1)return pick;
    const [j]=shape.children[i],b=layout[j];
    if(!b?.[2] || !live[j] || a[0]!==b[0] || a[1]!==b[1] ||
       !b[3].includes(i) || b[3].some(k=>k!==i && live[k]))return pick;
    const top=v.cards.find(c=>c.id===pick && c.ready && c.blind && !c.reserve && !c.forecast);
    if(!top?.face)return pick;
    const same=v.cards.filter(c=>c.ready && !c.forecast && c.face===top.face);
    if(!same.some(c=>c.reserve) ||
       unseenLimits(v,session.totals,session.supply)?.[top.face]===0)return pick;
    const board=same.find(c=>!c.reserve && !c.blind && eligible(c));
    if(board)return board.id;
    const reserve=same.find(c=>c.reserve && eligible(c) && !v.cards.some(lower=>
        lower.reserve && !lower.ready && lower.parents?.includes(c.id) &&
        (!lower.face || lower.face===top.face)));
    return reserve?.id??pick;
}

export function preferVisibleMatch(session,v,{action:pick,checked,routes,hidden}){
    // A tray guard can itself select the reserve. Apply this tie-break
    // to the final recommendation, preserving the verified route quality.
    if(typeof pick!=='number' || session.replayingPick || session.legacyBatch)return pick;
    if(checked && (hidden==null || routes?.get(pick)!==hidden))return pick;
    const eligible=c=>c.id!==v.lastUndo && (!checked || routes.get(c.id)===hidden);
    if(pick>=0)return stationaryAlternative(session,v,pick,eligible);
    const opening=session.useOpeningSearch && session.mode==='ordinary' &&
        !session.activeGold && !session.complete && !session.remaining;
    const paid=session.activeGold && session.remaining?.template;
    // Once at most one rotating tile remains, even a clear cannot
    // redistribute any faces. The ordinary tie-break is safe again.
    if(!(session.mappedOrdinary || opening || paid ||
         (session.mappedColor && session.world.colors.remaining<=1)))return pick;
    const top=v.cards.find(c=>c.id===pick && c.ready && c.reserve && !c.forecast);
    if(!top?.face || !v.cards.some(c=>c.reserve && !c.ready && !c.forecast && c.face===top.face &&
        c.parents?.length===1 && c.parents[0]===pick))return pick;
    // The depth of a stack is uncertain without a template or after
    // payout holes. A repeated reserve top can look like a stationary
    // board pick. Take the board copy first and keep both reserve copies.
    if(opening || paid){
        const other=v.cards.find(c=>c.ready && !c.reserve && !c.forecast &&
            c.face===top.face && eligible(c));
        return other?.id??pick;
    }
    const {slots,shape,live}=session.base.memory;
    let best=Infinity,choice=pick;
    for(const c of v.cards){
        if(!c.ready || !c.blind || c.reserve || c.forecast || c.face!==top.face || !eligible(c))continue;
        const i=slots.get(c.id);
        if(!live[i])continue;
        const rank=!shape.children[i].length?i:slidesAfterPick(session,i)?i+live.length:Infinity;
        if(rank<best){
            best=rank;
            choice=c.id;
        }
    }
    return choice;
}

// Keep the layout plan's answer as the reference, including its choice
// to transfer. The extra comparison must never discard a known clear.
export function reviewLastMove(session,v,pick,report){
    const n=v.tray.length, items=v.items;
    if(!session.mappedOrdinary || !items.move_out || items.revive || items.undo || items.shuffle ||
       pick==null || n<3 || n>6 || v.active<21 || v.active>165 ||
       typeof globalThis.templatePick!=='function' || session.replayingPick || session.legacyBatch)
        return pick;
    const card=v.cards.find(c=>c.id===pick);
    if(card && v.tray.filter(f=>f===card.face).length===2)return pick;
    const memory=session.base.memory, goal=n===6?1:2;
    const clears=knownClears(v,memory,pick,goal);
    if(clears===goal)return pick;
    const last={};
    const next=review(session,v,pick,true,last);
    if(next!==pick && clears && !knownClears(v,memory,next,1))return pick;
    if(report && (last.scores || next!==pick)){
        report.scores=last.scores;
        report.relative=last.relative;
    }
    return next;
}

// Keep the layout's advice, including its last-transfer review, as the
// reference. The native pass also checks routes through covered tiles.
export function reviewTray(session,v,pick,report){
    if(pick==null || pick==='revive' || pick==='shuffle')return pick;
    if(!session.mappedOrdinary && !session.mappedColor && !session.remaining?.template)return pick;
    const route=typeof pick==='number' && v.tray.length>=4 && v.tray.length<=6 &&
        v.active>=36 && v.active<=(session.mappedOrdinary?routeStart:204);
    if(!route && !needsReview(v,v.active))return pick;
    const next=reviewPosition(session,v,pick,false,true,null);
    if(next!==pick && report){
        delete report.scores;
        delete report.prefix;
    }
    return next;
}

export function review(session,v,pick,lastMove=false,report=null){
    return reviewPosition(session,v,pick,lastMove,false,report);
}

function reviewPosition(session,v,pick,lastMove,crowded,report){
    const solver=globalThis.templatePick;
    if(typeof solver!=='function'||session.replayingPick||session.legacyBatch||
       pick==null||pick==='revive'||v.tray.length>=7)return pick;
    const paid=session.remaining?.template;
    const lightning=session.activeGold && session.complete && !!session.round.slots;
    if(!session.mappedOrdinary&&!session.mappedColor&&!lightning&&!paid)return pick;
    const slots=paid?session.remaining.layout:session.round.slots;
    const active=paid?session.remaining.total-session.cleared:v.active;
    if(!slots||slots.length>maxSlots||active<18||active>maxSlots)return pick;
    if(!session.mappedOrdinary && active>213)return pick;
    const plan=session.mappedOrdinary?ordinaryPlan(session):'regular';
    // Without revive, rely on a transfer only while there is space to
    // make a pick first. The six-card tray keeps its existing safety check.
    const canTransfer=v.items.revive || (v.items.move_out && v.tray.length<6);
    const branches=plan==='branches' && !lastMove && active>165 && canTransfer && typeof pick==='number'
        ? pileLayout(session.base.memory.shape) : null;
    if(active>285 && !branches)return pick;
    const fitted=plan==='twin'||plan==='opening'||plan==='branches';
    // Rescue limits the switch to a proposed item or the last chances
    // after both transfers. Do not run a second solver to find this out.
    const pressure=plan==='pressure'||plan==='pressureFast'||(!v.items.revive && (plan==='late'||
        (plan==='rescue' && (typeof pick!=='number'||!v.items.move_out))));
    const interlocked=crowded||lastMove||plan==='twin'||(plan==='opening' && active>165)||
        (pressure && needsReview(v,active));
    // The native review checks the remaining items and actual tray routes.
    // A twelve-bolt map can compare items before the first revival.
    const compareItems=v.tray.length>=4 && (lightning ? v.lightningGoal===12 :
        (!v.items.revive && v.items.shuffle) || (interlocked && active>=21 && active<=165));
    if(typeof pick!=='number'&&(!compareItems||!items.includes(pick)))return pick;

    const m=session.base.memory,state=new Int32Array(header+maxSlots+6);
    state[0]=session.mappedColor?1:paid||lightning?2:0;
    state[57]=v.collected??0;
    if(lightning || paid)state[63]=v.lightningGoal??0;
    if(lightning)state[61]=session.goldPolicy?.expired??0;
    // Keep a short list when comparing clears from the start of a
    // regular game. The wider search follows a dedicated opening or
    // an initial phase above the ordinary route-review threshold.
    if(crowded && session.mappedOrdinary){
        if(plan==='twin')state[62]=2;
        else if(plan!=='branches' && (plan==='opening' || slots.length>routeStart))state[62]=1;
    }
    state[59]=crowded?5:lastMove?2:interlocked?1:branches?.pairedCover?4:branches?3:0;
    // Keep word 59 unchanged so older reviewers still run the full search.
    if(plan==='pressureFast' && state[59]===1)state[60]=1;
    state[1]=active;
    state[3]=Number(!!paid);
    for(let k=0;k<items.length;k++)if(v.items[items[k]])state[4]|=1<<k;
    state[5]=v.tray.length;
    state.set(v.tray,10);
    state[17]=session.lastPick?.card?.face??0;
    state.set(session.totals,18);
    if(branches)state.set(branches.markers,header);
    for(let i=0;i<slots.length;i++)if(m.live[i])state[header+i]|=present;
    if(session.mappedColor){
        const colors=session.world.colors;
        state.set(colors.taken,36);
        state[58]=colors.shown;
        for(const k of colors.known)if(!colors.fixed.has(k))state[header+k]|=rotating;
    }

    const previous=session.lastPick?.card;
    const priorColumn=previous?.reserve?Math.round(previous.x/session.pitch):null;
    const columns=session.reserveOrder??[...new Set([...session.columns.keys(),
        ...(priorColumn===null?[]:[priorColumn])])].sort((a,b)=>a-b);
    const reserve=new Map();
    for(const [key,list] of session.columns){
        const col=columns.indexOf(key);
        if(col<0||col>2||list.length>2)return pick;
        state[54+col]=list.length;
        for(let j=0;j<list.length;j++){
            if(!list[j])return pick;
            reserve.set(list[j].id,maxSlots+2*col+j);
        }
    }
    const idOf=a=>a==null?-1:reserve.get(a)??m.slots.get(a)??-1;
    const targets=new Map();
    for(const c of v.cards){
        if(c.forecast)continue;
        const i=idOf(c.id);
        if(i<0||i>=maxSlots+6||(i<maxSlots&&!(state[header+i]&present))){
            if(c.face)return pick;
            continue;
        }
        if(c.ready&&!c.face)return pick;
        if(state[header+i]&31)return pick;
        state[header+i]|=c.face|(c.ready?selectable:0);
        if(lightning&&c.ready&&c.face===17&&c.gold>0)
            state[header+i]|=Math.min(4,c.gold)<<12;
        if(c.ready)targets.set(i,c);
    }
    // An undo can cover a previously seen face and its blocker. Preserve
    // that observation for sampling only. The session drops stale faces
    // on a shuffle or redraw. After payout the same ID may be reused.
    if(!paid)for(const [id,card] of session.faces){
        const i=m.slots.get(id);
        if(i===undefined||i<0||i>=slots.length)continue;
        const flags=state[header+i];
        if((flags&present)&&!(flags&31))state[header+i]|=card.face;
    }
    state[6]=typeof pick==='number'?idOf(pick):itemBase-items.indexOf(pick);
    if(typeof pick==='number'&&!targets.has(state[6]))return pick;
    state[7]=idOf(v.undo);
    if(v.undo!=null){
        if(previous?.reserve){
            const col=columns.indexOf(priorColumn);
            state[7]=col<0||col>2?-1:maxSlots+2*col+state[54+col];
        }else if(paid){
            // After payout the next occurrence may reuse the screen ID.
            state[7]=session.remaining.pickedSlot??-1;
        }
    }
    state[8]=idOf(v.lastUndo);

    // A pressure decision changes only this request, never the layout.
    const cache=crowded?trayReviews:lastMove?lastMoveReviews:recent;
    const layout=geometry(slots,session.pitch,fitted,session.supply),last=cache.get(session);
    const same=last?.layout===layout&&state.every((value,i)=>value===last.state[i]);
    // Cache by template slot. A later scan of the same state may enumerate
    // visible cards in a different order, or omit a buried observation.
    const values=same?last.values:new Float32Array(maxSlots+6).fill(NaN);
    // Older hosts accept only the input buffers, or those plus scores.
    // The optional fourth buffer holds template slots, never screen indices.
    const route=same?last.route:branches && solver.length===4?new Int32Array(6).fill(-1):null;
    const choice=same?last.choice:route?solver(layout.buffer,state.buffer,values.buffer,route.buffer):
        solver.length===2?solver(layout.buffer,state.buffer):
        solver(layout.buffer,state.buffer,values.buffer);
    if(!same)cache.set(session,{layout,state,choice,values,route});
    if(compareItems&&choice<itemBase){
        const item=items[itemBase-choice];
        if(item==='undo'&&(v.undo==null||state[7]<0))return pick;
        return item&&v.items[item]?item:pick;
    }
    if(!targets.has(choice))return pick;
    const c=targets.get(choice);
    if(c.id===v.lastUndo)return pick;
    if(v.tray.length===6&&!v.items.revive&&v.tray.filter(f=>f===c.face).length!==2)return pick;
    if(report && route && route[0]===choice){
        // Resolve again on a cache hit. The same frame can arrive in a
        // different order. The normal multi-pick and tray guards still apply.
        const cards=session.observation?.v.cards??v.cards;
        const prefix=[];
        for(const slot of route){
            const tile=targets.get(slot);
            if(!tile || tile.blind || tile.reserve || tile.id===v.lastUndo)break;
            const i=cards.findIndex(a=>a.id===tile.id && a.face===tile.face && a.ready && !a.forecast);
            if(i<0 || prefix.includes(i))break;
            prefix.push(i);
        }
        report.prefix=prefix;
    }
    if(report && Number.isFinite(values[choice])){
        // The ordinary comparator reports net gains against a zero-valued
        // reference. Opening and interlocked searches have their own scales.
        report.relative=!interlocked && !branches && values[state[6]]===0;
        report.scores=v.cards.map(card=>{
            const value=values[idOf(card.id)];
            return card.ready && card.id!==v.lastUndo && Number.isFinite(value)?value:null;
        });
    }else if(report && choice!==state[6])delete report.scores;
    return choice===state[6]?pick:c.id;
}
