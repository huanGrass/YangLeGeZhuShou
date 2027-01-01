import {boltsNeeded} from './lightning.mjs';
import {SupplyPolicy} from './supply_policy.mjs';
import {ScreenLayers} from './gold_screen_layers.mjs';
import {liveLayers} from './gold_live_layers.mjs';
import {routeToBonus,rewardEstimate,rewardWeights} from './supply_gold_route.mjs';

// A matched map can name a fixed bolt before any of its pixels are visible.
// Only the route planner gets this extra blocked tile. The original view
// still owns all selections, counters, confirmations and saved observations.
export function planFixedBolts(v,session) {
    const fixed=session.supply?.lightning?.fixed;
    if(session.lightningGoal!==12 || !session.complete || !fixed?.length ||
       !v.items.shuffle || session.remaining)return v;
    const {live,slots,shape}=session.base.memory;
    const known=new Map(v.cards.map(c=>[c.id,c]));
    let cards;
    for(const position of fixed){
        const id=position+1, slot=slots.get(id);
        if(!live[slot] || id===v.lastUndo || known.has(id))continue;
        const parents=shape.blockers[slot].filter(j=>live[j]).map(j=>shape.sequence[j][0]);
        // Never fill an unknown blocker or interpret an absent top as a timer.
        if(!parents.length || parents.length>6 || parents.some(p=>!known.get(p)?.face))continue;
        const bolt={id,face:17,parents,ready:false,gold:0,blind:false,reserve:false,forecast:true};
        cards??=v.cards.slice();
        cards.push(bolt);
        known.set(id,bolt);
    }
    return cards?{...v,cards}:v;
}

// The bonus takes matching board tiles first. A copy still on the board
// proves that no reserve was needed for this symbol. Otherwise, even the
// smallest compatible supply may leave enough copies for every column
// after charging one whole triple (tray included).
export function retainedReserves(session,old,view,groups) {
    const {supply,columns,totals}=session;
    const kept=new Set();
    if(!groups.size || !supply?.lightning || totals.reduce((a,b)=>a+b,0)!==session.cleared)return kept;
    const stored=new Uint8Array(18);
    for(const column of columns.values())for(const c of column){
        if(!c?.face)return kept;
        stored[c.face]++;
    }
    const seen=new Uint16Array(totals);
    for(const f of old.tray)seen[f]++;
    for(const c of old.cards)if(!c.reserve && !c.forecast && c.face)seen[c.face]++;
    for(let i=1;i<=17;i++)seen[i]+=stored[i];
    const counts=supply.quotas.map(([n])=>n).sort((a,b)=>a-b);
    const bolts=supply.lightning.fixed.length+supply.lightning.random;
    const demand=seen.slice(1,17).sort().reverse();
    if(seen[17]>bolts || demand.some((n,i)=>n>(counts.at(-1-i)??0)))return kept;
    for(const f of groups){
        if(!stored[f])continue;
        const spent=totals[f]+3;
        const minimum=f===17 ? bolts : counts.find(n=>n>=seen[f]);
        const maximum=f===17 ? bolts : counts.at(-1);
        if(minimum-spent>=stored[f] || (maximum-spent>stored[f] && view.cards.some(c=>
            !c.reserve && !c.forecast && !c.parents.length && c.face===f)))kept.add(f);
    }
    return kept;
}

// Optional public-only experiment. A visible, still blocked gold face can
// serve as a cue to prepare distinct tray faces before its timer starts.
export function prepareReward(v,memory,plan,ticking,report=null) {
    const load=v.tray.length;
    // Slot seven is legal for the payout. Do not add a filler just to
    // occupy the sixth slot when the last revival has been spent.
    if(load>=6 || (load===5 && !v.items.revive && v.tray.filter(f=>f===17).length!==2))
        return null;
    let avoid=null;
    if(!ticking) {
        if(!plan.prepare || load>=plan.prepare) return null;
        const ready=new Set(v.cards.filter(c=>c.ready).map(c=>c.id));
        avoid=new Set();
        for(const c of v.cards) if(!c.reserve && !c.ready && c.face===17 &&
            c.parents.length===1 && ready.has(c.parents[0])) avoid.add(c.parents[0]);
        if(!avoid.size) return null;
    }
    const quality=rewardEstimate(v,memory);
    const depths=memory.pressure(v);
    const count=new Uint16Array(18);
    if(plan.copies) for(const c of v.cards) if(c.face && (c.ready || plan.known)) count[c.face]++;
    let best=null,score=-Infinity;
    const scores=report ? Array(v.cards.length).fill(null) : null;
    v.cards.forEach((c,i)=>{
        if(!c.ready || c.reserve || c.face===17 || v.tray.includes(c.face) || avoid?.has(c.id)) return;
        const size=plan.work ? memory.shape.work[memory.slots.get(c.id)]??0 : 0;
        const local=quality.places[i];
        const benefit=2*quality.faceValue(c.face,1,local);
        const value=rewardWeights.match*benefit+rewardWeights.source*local+
            depths[i]+(plan.work??0)*Math.sqrt(size)-(plan.copies??0)*(count[c.face]-1);
        if(scores)scores[i]=value;
        if(value>score) {best=c.id;score=value;}
    });
    if(best!==null)report?.(scores,'bonus');
    return best;
}

// Count the opening choices feeding substantial piles. Independent medium piles
// compete with the deepest pile for the same tray space. No faces are needed.
export function openingBalance(shape) {
    let deep=0, other=0;
    for(let i=0;i<shape.parents.length;i++) {
        if(shape.parents[i].length || shape.sequence[i][2]===2) continue;
        if(shape.span[i]>60) deep++;
        else if(shape.span[i]>20) other++;
    }
    return deep ? Math.max(.6,deep/(deep+other)) : 1;
}

// Only initially free, non-blind choices outside the deepest stacks count.
// This is a heuristic allowance for missed deadlines, not an inventory count.
export function goldAllowance(shape) {
    let outside=0;
    for(let i=0;i<shape.parents.length;i++)
        if(!shape.parents[i].length && shape.sequence[i][2]!==2 && shape.span[i]<=60) outside++;
    return Math.min(6,Math.round(outside/2));
}

// The caller provides the observed overlap graph and optional running policy.
export function supplyGoldForShape(shape,options,history=[],opening=null,observedPolicy=null) {
    if(!options) throw new Error('New gold layouts require explicit strategy settings');
    if(options.chase && (!Number.isInteger(options.chase.need) || options.chase.need<0 || options.chase.need>3))
        throw new RangeError('Plan the last zero to three gold cards');
    if(options.opening==='old' && !opening) throw new Error('Legacy opening requires an archived layout');
    if(opening && history.length) throw new Error('The legacy planner requires a fresh opening');
    if(options.balance) {
        options={...options,center:openingBalance(shape),late:{...options.late,center:1}};
    }
    let limit=options.planGold?.limit==='auto' ? goldAllowance(shape) : (options.planGold?.limit??Infinity);
    const policy=observedPolicy??new SupplyPolicy(shape,options);
    // Predict the payout throughout the opening. Charge for missed deadlines
    // only once the allowance based on the public layout has been used.
    const normal=options.timers && {...options,clock:options.timers};
    const urgent=options.timers?.urgent && {...options,clock:options.timers.urgent};
    // After payout, opening a known face no longer starts a timer.
    // Keep move-out in reserve while a revival is still available.
    // The paid board has holes. Keep using its observed edges, but spend
    // the search budget on ordinary clears and on saving the remaining items.
    const afterReward={...options,cover:0,late:{...options.late,revive:true},...options.afterReward};
    const geometry=options.reward?.geometry;
    let screen=null;
    let expired=0, rewardStart=null;
    function record(view,action) {
        const paid=policy.memory.paid;
        if(screen) {
            screen.observe(view);
            screen.record(view,action);
        }
        if(Number.isFinite(limit) && !policy.memory.paid && typeof action==='number')
            for(const c of view.cards) if(c.ready && c.gold===1 && c.id!==action) expired++;
        policy.record(view,action);
        if(!paid && policy.memory.paid && geometry && geometry!=='bridge')
            screen=new ScreenLayers(policy.memory,view,action);
    }
    for(const {view,action} of history) {
        policy.memory.sync(view);
        record(view,action);
    }
    return {
        get expired(){return expired;},
        get rewardStart(){return rewardStart;},
        record(v,a) {
            if(opening && !policy.memory.paid) opening.record(v,a);
            record(v,a);
        },
        decide(v,reportScores=null) {
            rewardStart=null;
            if(opening && !policy.memory.paid) {
                policy.memory.sync(v);
                return opening.decide(v).action;
            }
            // Rebuild only the scoring view. Keep the ordinary action history
            // intact for undo and fall back if the screen admits no assignment.
            let model=null;
            if(geometry && policy.memory.paid) {
                const projection=screen?.observe(v);
                if(projection || geometry==='bridge') {
                    model=Object.create(policy.memory);
                    if(projection) Object.assign(model,projection);
                    if(geometry!=='screen') model.pressure=view=>{
                        const depth=liveLayers(shape,model.live);
                        return view.cards.map(c=>c.reserve?0:depth[model.slots.get(c.id)]??0);
                    };
                }
            }
            if(normal) {
                const current=policy.memory.shape;
                if(options.planGold?.limit==='auto' && current!==shape)
                    limit=goldAllowance(current);
                const need=boltsNeeded(v);
                const closing=options.approach && !policy.memory.paid && v.lightningGoal===12 &&
                    need>0 && need<=3 && (v.active<=135 || (!v.items.revive && !v.items.move_out));
                const timing=urgent && (expired>=limit || closing) ? urgent : normal;
                policy.options=policy.memory.paid ? afterReward :
                    closing ? {...timing,...options.approach} : timing;
                if(options.balance && current!==shape)
                    policy.options={...policy.options,center:openingBalance(current)};
            }
            const pick=policy.decide(v,model,reportScores);
            if(policy.memory.paid || v.tray.length===7) return pick;
            const chase=options.chase;
            if(chase && boltsNeeded(v)<=chase.need &&
               (typeof pick==='string' || v.tray.length>=(chase.load??0))) {
                const planned=routeToBonus(v,policy.memory,chase,reportScores);
                if(planned!==null) {
                    rewardStart=planned;
                    return planned;
                }
            }
            const gold=v.cards.filter(c=>c.gold && c.ready).sort((a,b)=>a.gold-b.gold);
            if(!gold.length && boltsNeeded(v)===1 && options.reward?.prepare)
                return prepareReward(v,policy.memory,options.reward,false,reportScores)??pick;
            if(!gold.length) return pick;
            const held=v.tray.filter(f=>f===17).length;
            // Optional policy for a deadline that the ordinary beam ignores.
            // Use the visible countdown and prior misses, never a hidden gold count.
            const deadline=options.deadline;
            if(deadline && boltsNeeded(v)>1 && expired>=deadline.after && expired<=(deadline.until??Infinity) &&
                gold[0].gold<=deadline.ticks && typeof pick==='number' &&
                (held===2 || v.tray.length<=(v.items.revive?deadline.funded:deadline.spent))) {
                return gold[0].id;
            }
            if(boltsNeeded(v)===1) {
                if(gold.at(-1).gold>1 && v.tray.length<6)
                    return prepareReward(v,policy.memory,options.reward??{},true,reportScores)??gold[0].id;
                return gold[0].id;
            }
            // A timer-aware beam has already scheduled every reachable gold.
            // The single-step overrides below are for the earlier policies.
            if(normal) return pick;
            // Let the beam schedule gold alongside ordinary matches until the
            // reward is close. Only the publicly collected count is known.
            if(options.planGold && expired<limit) {
                if((held===2 && options.planGold.pairs) ||
                   (boltsNeeded(v)<=options.planGold.forceWithin && v.tray.length<=(options.goldLoad??4)))
                    return gold[0].id;
                return pick;
            }
            if(held===2 || (v.tray.length<=(options.goldLoad??4) &&
                (gold[0].gold<=(options.ticks??2) || held && !options.ticks || boltsNeeded(v)<=3))) return gold[0].id;
            return pick;
        }
    };
}
