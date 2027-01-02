import {assessLayers,rewardLayers} from './screen_layers.mjs';
import {GoldMemory, hasLightningEdge} from './screen_gold_memory.mjs';
import {defaultGoal,immediateReward} from './lightning.mjs';
import {templateSupply} from './cloud_map.mjs';
// Score an observed board using its confirmed history and remaining items.
import {createRunner} from './screen_hint.mjs';
import {HintSession,ManualSession} from './screen_hint_session.mjs';
import {undoSingle} from './supply_undo_single.mjs';
import {planFixedBolts,retainedReserves,supplyGoldForShape} from './screen_gold.mjs';
import {guardReturnedPick,protect} from './tray_routes.mjs';
import {forecastExit,probeAtFour,verifyProbe} from './tray_forecast.mjs';
import {compareExits} from './supply_escape.mjs';
import {preferVisibleMatch,rememberColumns,review,reviewLastMove,reviewTray} from './template_review.mjs';
import {WorldPlan} from './screen_world.mjs';
import {SnapshotCheckpoint} from './snapshot_checkpoint.mjs';
import {RevealBook,plan,checkBatch,commitBatch,checkGap,recoverColorPair,recoverStackTurn,visiblePicks} from './snapshot_sequence.mjs';
import {expectedMoves,matchExpected,remainingMoves} from './expected_moves.mjs';
import {repeatCandidates,singleBoardSource,paidBoardSource,paidReveal,undoUnplaced,
    followRepeat,comparePicks,recoverPlainPick} from './pick_recovery.mjs';

const settings=JSON.parse(host('module','supply_settings.json'));
const preset=settings.general_v2;
const ordinary={...settings[preset.ordinary],wideBeam:true,nativeBeam:true};
const mapped={...ordinary,width:36,discount:.96,cost:2,deferLeaves:true};
const mappedOrdinary={...mapped,transfer:{at:132,cost:48},trackPrefix:true};
const firstBoard={...ordinary,width:30,discount:.96,cost:2,guard:31};
const color={...ordinary,early:{width:28}};
// A reserve top can get buried again by a second transfer. Prefer spending
// it on a match over taking a loose board tile that can safely wait.
const specialLate={...ordinary.late,reserve:2.8,loose:1,guard:31};
const rebalance={from:156,until:57,blind:1.1,middle:1.16,deep:.95};
// Rotating faces can invalidate a planned match after the next clear.
// Keep flexible board copies for later, even when a redraw leaves just one.
const mappedColor={...mapped,width:28,guard:31,
    late:{...specialLate,keepFree:5,keepShallow:2},rebalance};
const rotatingColor={...mappedColor,focus:1.55};
const gold={...settings[preset.gold],...settings.general_v3.gold,wideBeam:true,nativeBeam:true,
    afterReward:{...ordinary,width:28,discount:.96,cost:2,late:specialLate,rebalance},
    reward:preset.reward,chase:settings.gold_route};
// Without a template the number of spare timers is unknown. Give
// visible countdowns a modest priority before the urgent phase.
const firstGold={...gold,width:30,discount:.96,cost:2,guard:31,afterReward:firstBoard,
    timers:{...gold.timers,take:1.5,miss:4}};
// A longer collection phase can exhaust both transfers before payout.
// Keep shallow matches in hand and compare longer routes through deep piles.
const twelveGold={...gold,width:32,discount:.96,cost:2,focus:1.7,at:117,
    keepFree:5,keepShallow:2,debt:1.2,
    // Keep a loose match for later. Give a pick that opens an unknown
    // face extra weight and check all item budgets before filling slot six.
    approach:{hidden:2,keepFree:6,guard:31,saveUndo:false,
        transfer:{at:156,cost:85}},
    deadline:{after:4,until:6,ticks:1,funded:4,spent:4},
    // Rank the piles that survived the random removal. Compare a route
    // through one transfer without treating it as a real extra tray slot.
    afterReward:{...gold.afterReward,liveWork:true,width:32,keepFree:4,keepShallow:2,
        late:{...specialLate,reserve:5},debt:1.08,blind:1.1,transfer:{at:135,cost:50}}};

// With at most two misses to spare, give deadlines urgent weight from turn one.
// Learned templates and older checkpoints still use the layout-based limit.
function mappedGold(cloud,goal,supply,slots) {
    const options=goal===12 ? twelveGold : gold;
    const spare=cloud?.lightningAllowance;
    // An early transfer is costly on this long two-pile layout. Let
    // the ordinary beam spend up to three spare timers before switching
    // to urgent weights. A live last bolt still has its own guard.
    if(goal===12 && spare===6 && slots?.length===282 && supply?.quotas?.length===14 &&
       supply.lightning?.fixed?.length===12 && supply.lightning.random===6){
        let blind=0,open=0,covers=0;
        for(const [,,stack,above] of slots){
            if(stack)blind++;
            if(!above.length)open++;
            covers=Math.max(covers,above.length);
        }
        if(blind===21 && open===36 && covers===42)
            return {...options,planGold:{...options.planGold,limit:3}};
    }
    return cloud?.mode==='gold' && Number.isInteger(spare) && spare>=0 && spare<=2 ?
        {...options,planGold:{...options.planGold,limit:0}} : options;
}

import {applyStructure,Remaining} from './screen_structure.mjs';

// Without a verified daily template, infer special rules from visible evidence.
function specialMode(view) {
    if (view.tray.includes(17) || view.cards.some(c=>c.face===17 || hasLightningEdge(c)))
        return 'gold';
    if (view.cards.some(c=>c.marked && !c.reserve && !c.parents.length))return 'color';
    return null;
}

// Work on the display copy only, after all guards and comparisons. A
// relative review replaces the first score of each compared tile with
// the same baseline plus its net gain. Zero is a real comparison result.
function displayScores(v,initial,reviewed,choice,result) {
    const comparison=result.exitScores ?? (result.action===choice ? reviewed.scores : null);
    let offset=0;
    if(comparison && !result.exitScores && reviewed.relative){
        let best=-Infinity;
        for(let i=0;i<v.cards.length;i++){
            if(v.cards[i].ready && Number.isFinite(initial[i])) best=Math.max(best,initial[i]);
        }
        if(Number.isFinite(best)) offset=best;
    }
    return v.cards.map((card,i)=>{
        if(!card.ready || (result.routes && result.routes.get(card.id)!==result.hidden))
            return null;
        const value=comparison?.[i];
        return Number.isFinite(value) ? offset+value : initial[i]??null;
    });
}

// The final action can come from a hard rule rather than a numerical
// comparison. Resolve overrides and ties at the precision of the overlay,
// after filtering unsafe slots and mapping back to screenshot indices.
function overlayScores(scores,pick) {
    if(pick==null) return scores;
    let other=-Infinity;
    for(let i=0;i<scores.length;i++)
        if(i!==pick && Number.isFinite(scores[i])) other=Math.max(other,scores[i]);
    if(!Number.isFinite(other)) return scores;
    const top=Number(other.toFixed(2));
    if(Number.isFinite(scores[pick]) && Number(scores[pick].toFixed(2))>top) return scores;
    const display=scores.slice();
    display[pick]=Number((top+.01).toFixed(2));
    return display;
}

class PlaySession extends ManualSession {
    constructor(round,pitch,options) {
        super(round,pitch,{...options,maxFace:17});
        this.collected=0;
        this.lightningGoal=defaultGoal;
        this.detected=null;
        this.resume(null,false);
    }
    resume(previous,pendingShuffle) {
        this.lastPick=previous;
        const player=this;
        const engine={
            memory:this.base.memory,
            decide:(v,_,report)=>this.activeGold ? this.goldPolicy.decide(planFixedBolts(v,this),report) :
                this.base.decide(v,null,report),
            record(v,a) {
                if (player.activeGold) player.goldPolicy.record(v,a);
                else player.base.record(v,a);
                if (typeof a==='number' && v.cards.some(c=>c.id===a && c.gold>0))
                    player.collected++;
            }
        };
        const ranked=undoSingle(engine,{preferStack:true,guardUndo:true,previous,pendingShuffle});
        this.policy={
            record:ranked.record,
            decide:(v,report)=>{
                // A verified final bolt can precede the actual reward frame.
                // Do not run the paid-board projection on the old layout.
                if(this.activeGold && !this.goldMap.after && this.collected===this.lightningGoal){
                    this.check=null;
                    return null;
                }
                let scores=Array(v.cards.length).fill(null), mode=null;
                const evidence=this.activeGold && this.goldMap.after ?
                    rewardLayers(v,this.goldMap) : assessLayers(v,this.round,this.world?.history?.book);
                this.layerCheck=evidence;
                const observed=evidence?.view??v;
                if(this.replayingPick && !this.activeGold && !this.remaining){
                    // Observation has already refreshed the graph, colours
                    // and inventory. Keep the normal policy's slot mapping
                    // without searching for a move the player already made.
                    this.base.memory.sync(observed);
                    this.check=null;
                    return null;
                }
                const planned=this.activeGold && !this.complete?this.goldMap.preview(observed):observed;
                // Keep display values out of the decision. The tray guards
                // and exit sampler must still see the original search scores.
                const reviewed={};
                const a=ranked.decide(planned,(values,kind,prefix)=>{
                    if(kind==='bonus' || kind==='escape'){
                        reviewed.scores=values;
                        reviewed.relative=kind==='escape';
                    }
                    else {scores=values.slice();mode=kind;this.prefix=prefix;}
                });
                scores.length=v.cards.length;
                const first=review(this,planned,a,false,reviewed);
                const reference=reviewLastMove(this,planned,first,reviewed);
                const choice=reviewTray(this,planned,reference,reviewed);
                if(choice!==reference)this.prefix=null;
                if(reviewed.prefix)this.prefix=reviewed.prefix;
                const result=protect(planned,this.base.memory,choice,scores);
                const colors=this.mappedColor ? this.world.colors : null;
                if(this.mappedOrdinary || colors)
                    forecastExit(planned,this.base.memory,result,colors);
                if(colors || this.remaining?.template)
                    probeAtFour(planned,this.base.memory,result);
                if(this.mappedOrdinary || colors?.remaining<=1 ||
                   this.remaining?.template)
                    compareExits(planned,this.base.memory,result,scores,this.supply,this.totals);
                if(planned!==observed && result.checked && result.hidden && v.tray.length===5)
                    result.risk='此步依赖暗牌，请先核对盲堆色边，取一张后重新截图。';
                if(this.activeGold && result.checked && result.action===null){
                    const memory=this.remaining || this.complete ? this.base.memory : null;
                    const attempt=this.goldMap.lastChance(observed,memory);
                    if(attempt!==null){
                        result.action=attempt;
                        result.risk='没有确定三消，试探有风险。只取这张，再截图核对。';
                    }
                }
                if(evidence?.doubt && result.checked && result.hidden && v.tray.length===5)
                    result.risk='领奖后原位可能还有一层。取一张后先截图，确认暗牌已露出。';
                verifyProbe(planned,this.base.memory,result,scores,colors,
                    this.mappedOrdinary ? this.supply : null,this.totals);
                result.action=preferVisibleMatch(this,planned,result);
                const bolt=this.activeGold && !this.goldMap.after ?
                    immediateReward(v,result.action,this.goldPolicy.rewardStart) : null;
                if(bolt!==null){
                    this.check={checked:true,action:bolt};
                    this.prefix=null;
                    report?.(scores.fill(null),'bonus');
                    return bolt;
                }
                this.check=result;
                if (result.checked && result.action===null) {
                    report?.(scores.fill(null),null);
                    return null;
                }
                const chosen=v.cards.findIndex(c=>c.id===result.action);
                const probe=chosen>=0 && result.checked && !result.routes && !!result.risk;
                // A probe has no verified alternatives.
                if(chosen<0 || probe) scores.fill(null);
                else scores=displayScores(v,scores,reviewed,choice,result);
                report?.(scores,probe ? 'probe' : result.changed ? 'clear' : mode);
                return result.action;
            }
        };
    }
    get mode(){
        return this.rules==='auto' ? this.detected??'ordinary' : this.rules;
    }
    get mappedOrdinary(){
        return this.mode==='ordinary' && this.complete && !!this.round.slots;
    }
    get mappedColor(){
        return this.mode==='color' && this.complete && !!this.round.slots &&
            this.world?.colors.complete===true;
    }
    get mayChangeColor(){
        return this.mode==='color' || (this.rules==='auto' && !this.detected);
    }
    observe(view) {
        this.detected??=specialMode(view);
        this.world?.prepare(view,this.mode!=='gold');
        const obs=super.observe(view);
        if(this.complete||this.remaining?.template)rememberColumns(this);
        const {v,index}=obs;
        for (const [i,c] of v.cards.entries()) {
            if (c.face===17 && c.ready && !c.reserve) {
                const timer=view.cards[index[i]].gold;
                if (Number.isInteger(timer) && timer>=1 && timer<=4) c.gold=timer;
            }
        }
        if(this.world && this.mode!=='gold'){
            if(this.mayChangeColor && this.world.colors.observe(view,obs))
                this.detected??='color';
            const memory=this.base.memory,pressure=memory.pressure;
            memory.pressure=(current=v)=>this.world.adjust(current,pressure.call(memory,current),index,this.mode);
        }
        this.activeGold=this.mode==='gold';
        v.collected=this.collected;
        if (this.activeGold) {
            v.lightningGoal=this.lightningGoal;
            this.goldMap??=new GoldMemory(this.round,view.pitch??this.pitch,this.world?.stacks);
            this.goldMap.observe(view,index);
            if(this.world)this.world.stacks=this.goldMap.stacks.archive;
        }
        applyStructure(this,view,obs);
        if(this.undoFollowup!=null && !this.legacyBatch)
            guardReturnedPick(v,this.base.memory,this.undoFollowup);
        this.refineOpening(view,obs);
        if(this.activeGold){
            if(!this.complete){
                const memory=this.base.memory,prior=memory.pressure;
                memory.pressure=(current=v)=>this.goldMap.adjust(current,prior.call(memory,current));
            }
            const options=this.goldMap.startedComplete ? mappedGold(
                this.world?.history?.original?.cloud,this.lightningGoal,this.supply,this.round.slots) :
                this.estimateDepth || this.remaining?.estimateDepth ? firstGold : {...gold,afterReward:null};
            this.goldPolicy??=supplyGoldForShape(this.base.memory.shape,options,[],null,this.base);
        } else if(this.mappedColor){
            const colors=this.world.colors;
            const priority=colors.rotatingPriority(v,this.totals,this.supply,this.base.memory);
            this.base.options=priority ? {...rotatingColor,rotation:priority} :
                colors.remaining>1 ? rotatingColor : mappedColor;
        } else this.base.options=this.useOpeningSearch ? firstBoard :
            this.mode==='color' ? color : this.mappedOrdinary ? mappedOrdinary : ordinary;
        return obs;
    }
    decide(view,scores,index) {
        this.prefix=null;
        // Full learned maps reuse the pressure function on the next frame.
        const memory=this.base.memory,original=memory.pressure;
        try{
            const action=super.decide(view,scores,index);
            // Only after the seventh-slot check do we know whether a probe
            // or forced exit was the sole remaining unscored recommendation.
            if(typeof action==='number' && scores && !scores.some(Number.isFinite)){
                const obs=this.observation;
                scores[index ? index[action] : action]=memory.pressure(obs.v)[obs.index.indexOf(action)];
            }
            return action;
        }finally{
            if(this.complete)memory.pressure=original;
        }
    }
    confirm(){
        if(this.pending)this.remaining?.confirm(this.base.memory,this.pending);
        if(this.pending && this.activeGold)this.goldMap?.confirm(this.pending.a,this.pending.card);
        const plan=this.world;
        if(!plan || !this.pending || this.activeGold)return super.confirm();
        const keep=[];
        if(this.pending.a==='shuffle'){
            for(const key of plan.colors.known)if(!plan.colors.fixed.has(key) && this.faces.has(key+1))
                keep.push([key,this.faces.get(key+1),this.confirmed.has(key)]);
        }
        plan.confirm(this,this.pending);
        super.confirm();
        for(const [key,card,seen] of keep){
            this.faces.set(key+1,card);
            if(seen)this.confirmed.add(key);
        }
    }
}

export class PlayHint extends HintSession {
    constructor(input,history=null) {
        super(input,history,PlaySession);
        const cloud=history?.original?.cloud;
        if(this.matched){
            this.session.supply=templateSupply(history?.original,this.round.slots.length);
            const goal=this.session.supply?.lightning?.goal??cloud?.lightningGoal;
            if(cloud?.mode==='gold' && Number.isInteger(goal) && goal>0 && goal<=this.round.slots.length)
                this.session.lightningGoal=goal;
        }
        const mode=cloud?.mode??input.resumeMode;
        if(cloud?.mode==='ordinary')this.session.reviewV1=cloud.reviewV1;
        if(mode==='color' || mode==='gold')this.session.detected=mode;
    }
    // A local segment retains the verified lightning counter only.
    // Never attach old slot IDs, hidden faces or an undo target.
    resumeGold(prior,input){
        const s=this.session;
        s.detected='gold';
        s.lightningGoal=prior.session.lightningGoal;
        s.collected=prior.session.collected;
        if(prior.paid){
            this.paid=true;
            s.base.memory.paid=true;
            s.goldMap=new GoldMemory(this.round,s.pitch);
            s.goldMap.reward({cards:[]},input,null);
        }
    }
    mayRecolor(old,now,pick,item,input){
        const s=this.session,hand=this.frame.view.tray;
        if(!pick || item || old.reserve || now.reserve || !s.mayChangeColor ||
            input.tray.length!==hand.length-2 ||
            hand.filter(f=>f===pick.face).length!==2)return false;
        const colors=s.world.colors, key=s.token(old)-1;
        if(colors.fixed.has(key))return false;
        if((old.marked && now.marked && old.face<=16 && now.face<=16) ||
            colors.canChange(old.face,now.face))return true;
        // A reserve pick exposes no board tile. A newly readable rotating
        // frame at the same centre can therefore establish the redraw even
        // if the old frame was obscured or its face was not yet catalogued.
        return !!pick.reserve && !input.spent?.length && !input.pendingShuffle &&
            !old.blind && !now.blind && now.marked && old.face<=16 && now.face<=16 &&
            (!this.matched || colors.known.has(key)) &&
            Math.max(Math.abs(old.x-now.x),Math.abs(old.y-now.y))<.04*s.pitch &&
            !input.cards.some(c=>c.reserve && Math.abs(c.x-pick.x)<.35*s.pitch);
    }
    pendingBonus() {
        // The final timed card can reach the tray one capture before the
        // payout. Only an actually verified timed pick qualifies.
        const hand=this.frame?.view.tray, previous=this.beforePick?.tray;
        if (this.paid || this.session.collected!==this.session.lightningGoal || !hand || !previous ||
            this.picked?.face!==17 || !(this.picked.gold>=1 && this.picked.gold<=4) ||
            this.picked.reserve || this.picked.parents.length) return false;
        const expected=[...previous,17];
        const rest=expected.filter(f=>f===17).length===3 ? expected.filter(f=>f!==17) : expected;
        return rest.length===hand.length && rest.slice().sort((a,b)=>a-b)
            .every((f,i)=>f===hand.slice().sort((a,b)=>a-b)[i]);
    }
    bonusEvidence(input) {
        const delayed=this.pendingBonus();
        // Do not count a second pick if the final one is already verified.
        if (this.paid || (!delayed && this.session.collected+1!==this.session.lightningGoal) || input.tray.length || !this.frame ||
            (delayed && input.spent?.length) || input.cards.some(c=>c.gold>0) || !input.cards.length) return null;
        const old=this.frame.view;
        const tops=input.cards.filter(c=>!c.parents.length);
        const gone=old.cards.filter(c=>!c.parents.length && !tops.some(n=>
            c.reserve===n.reserve && n.face===c.face &&
            // A fresh lightning tile one stack step away may have
            // the same face, but is no longer the collected timer.
            Math.max(Math.abs(c.x-n.x),Math.abs(c.y-n.y))<this.session.pitch*(c.blind ? .10 : .12)));
        let timer=delayed ? null : gone.find(c=>c.gold>0);
        // A new, untimed copy may replace the lightning at the same centre.
        // Even with no other disappearance, a single ordinary pick cannot
        // empty a hand of four or more. Require one timer and no item use.
        if(!delayed && !timer && old.tray.length>=3 && (gone.length || old.tray.length>=4) &&
            !input.spent?.length){
            const active=old.cards.filter(c=>!c.parents.length && !c.reserve && c.gold>0);
            if(active.length===1 && tops.some(c=>!c.reserve && c.face===17 &&
                (gone.length || c.gold===0) &&
                Math.max(Math.abs(c.x-active[0].x),Math.abs(c.y-active[0].y))<this.session.pitch*.10))
                timer=active[0];
        }
        if(!delayed && !timer)return null;
        // A payout can remove the entire old surface and reveal the last
        // triple. Still check every vanished face against its quota below.
        const lastTriple=input.cards.length===3 && tops.length===3 && tops[0].face &&
            tops.every(c=>c.face===tops[0].face) && !input.spent?.length;
        if(!lastTriple && gone.length===old.cards.filter(c=>!c.parents.length).length)return false;
        const hand=delayed ? old.tray : [...old.tray,17];
        const triple=hand.filter(f=>f===17).length===3;
        const rest=triple ? hand.filter(f=>f!==17) : hand;
        const quota=new Map(rest.map(f=>[f,3-rest.filter(n=>n===f).length]));
        // When the final bolt itself completed a triple, the bonus can
        // remove a board triple even if the intermediate tray was empty.
        const other=gone.find(c=>c!==timer);
        if (!rest.length && other) quota.set(other.face,3);
        for (const c of gone) if (c!==timer) {
            if (!quota.get(c.face)) return false;
            quota.set(c.face,quota.get(c.face)-1);
        }
        return {old,timer,delayed,triple,rest};
    }
    afterBonus(input) {
        // Re-anchor after the verified reward while retaining the original map.
        const evidence=this.bonusEvidence(input);
        if(!evidence)return false;
        const {old,timer,delayed,triple,rest}=evidence;
        const cleared=this.session.cleared+3*(Number(triple)+Math.max(1,new Set(rest).size));
        const steps=this.steps+Number(!delayed);
        const remaining=new Remaining(this.session,old,timer);
        const fresh=new PlayHint(input);
        fresh.session.remaining=remaining;
        if(this.history?.file){
            // The verified graph stays immutable. Remaining saves only
            // separate observed position runs and keeps the checkpoint alive.
            const h=this.history;
            fresh.history={file:h.file,prior:h.prior,known:h.known,covered:h.covered,
                verify(){},update(){},missingReveals(){return []}};
        }
        fresh.round.site=null;
        fresh.session.detected='gold';
        fresh.session.lightningGoal=this.session.lightningGoal;
        fresh.session.collected=this.session.lightningGoal;
        fresh.session.base.memory.paid=true;
        fresh.session.cleared=cleared;
        if(remaining.template){
            // A known triple stays known after re-anchoring. If the tray
            // emptied on the final pick, the bonus chooses an unknown kind.
            const before=this.session,after=fresh.session,groups=new Set(rest);
            // The reward may have removed tiles from the middle of any
            // stack. Only the totals survive, never a new fixed-slot match.
            if(groups.size)after.supply=before.supply;
            after.totals=before.totals.slice();
            if(triple)after.totals[17]+=3;
            for(const face of groups)after.totals[face]+=3;
            after.reserveOrder=before.reserveOrder;
            // Keep a buried reserve only if it could not have been removed
            // and the same top is still present. Allocate fresh local IDs.
            const kept=retainedReserves(before,old,input,groups);
            if(groups.size)for(const c of input.cards){
                if(!c.reserve)continue;
                const key=Math.round(c.x/after.pitch),list=before.columns.get(key);
                if(list?.length===2 && list[1]?.face===c.face && list[0] &&
                   (!groups.has(list[0].face) || kept.has(list[0].face)))
                    after.columns.set(key,list.map(({face})=>({face,id:after.nextReserve--})));
            }
        }
        fresh.session.goldMap=this.session.goldMap;
        fresh.session.goldMap?.reward(old,input,timer);
        Object.assign(this,fresh,{steps,stamp:null,frame:null,paid:true});
        return true;
    }
    advise(input,won=false) {
        this.afterBonus(input);
        const s=this.session;
        // Legacy checkpoints may contain the old 'world' setting.
        s.rules=['ordinary','gold','color'].includes(input.rules) ? input.rules : 'auto';
        s.world??=new WorldPlan(input,this.history,this.round);
        s.world.colors.setFaces(input.colorFaces);
        const r=super.advise(input,won);
        if (!r) return null;
        const issue=s.remaining?.save();
        const waiting=this.pendingBonus();
        return {...r,...s.world.status(s.mode),profile:s.mode,detected:s.detected,
            scores:waiting ? r.scores.map(()=>null) : overlayScores(r.scores,r.index),
            ...(waiting ? {index:null,item:null,awaitingMove:true} : {}),
            cloudMap:this.history?.original?.cloud,
            checked:!waiting && !!s.check?.checked,risk:waiting ? '等待闪电奖励结束。' : s.check?.risk,rerouted:!!s.check?.changed,
            paid:!!this.paid,visibleStacks:s.goldMap?.stacks.status()??[],
            issue:issue??r.issue,
            collected:s.collected,...(s.activeGold?{lightningGoal:s.lightningGoal}:{})};
    }
}

// Each observation here is supplied by a separate press of the screenshot
// button. A second view of a settling board never records another pick.
class SnapshotHint extends PlayHint {
    static Checkpoint=SnapshotCheckpoint;
    prepareMoves(result,multiStep){
        const tail=multiStep && remainingMoves(this,result);
        if(tail){
            const {picks,offset}=tail;
            // Leave the fresh decision intact for switching back to single
            // mode. Its scores and tool suggestions do not describe the tail.
            const keepScores=!offset && result.index===picks[0] && result.scoreMode==='beam' && !result.risk;
            const next={...result,index:picks[0],item:null,multiPick:picks,
                ...(offset ? {pickOffset:offset} : {}),
                ...(!keepScores ? {scoreMode:'sequence',scores:result.scores.map(()=>null),
                    checked:false,rerouted:false,risk:null} : {})};
            const plan=expectedMoves(this,next,picks);
            if(plan){
                this.expected=plan;
                return next;
            }
        }
        const picks=multiStep && result.index!=null ? visiblePicks(this,result) : null;
        this.expected=expectedMoves(this,result,picks);
        return picks ? {...result,multiPick:picks} : result;
    }

    expectedItem(input,item){
        if(item==='shuffle' && !input.spent?.includes(item))return null;
        // After matching the predicted tray and reserve, use the same
        // board, button and stack checks as for an unsuggested tool.
        const change=super.transition(input);
        return change?.item===item && !change.card ? change : null;
    }

    constructor(input,history=null){
        super(input,history);
        if(history)history.keepCoveredFrame=true;
        if(history?.file && !this.matched && this.round.site)
            history.book=new RevealBook(history.original?.reveals);
    }

    // A prior release may have shown multiple picks just before shutdown.
    // Verify those once at restore, without issuing a new sequence.
    restoreLegacyOffer(input,result){
        this.offer=null;
        try {
            this.offer=plan(this,input,result);
        } catch {
            // An unsupported layout must not block single-tile advice.
        }
    }

    checkSequence(input){
        try {return checkBatch(this,input);}
        catch {return null;}
    }

    acceptSequence(input){
        const checked=this.checkSequence(input);
        this.offer=null;
        return checked ? commitBatch(this,checked) : null;
    }

    restoreStackSite(change,expected){
        // At the bottom of a stack the repeated edges disappear. Keep the
        // finer grid only for a single visible top at a known, exact site.
        // The base transition has already verified the tray and all tops.
        const old=this.frame.view.cards.filter(c=>c.blind && !c.reserve && !c.parents.length);
        const pitch=this.session.pitch, pick=change.card?.value;
        const frame=change.frame, view=frame.view;
        const candidates=view.cards.filter(c=>{
            if(c.reserve || c.blind || c.marked || c.parents.length)return false;
            if(this.round.id({...c,blind:true})!==expected)return false;
            return old.some(p=>{
                const dx=Math.abs(c.x-p.x)/pitch,dy=Math.abs(c.y-p.y)/pitch;
                if(p!==pick)return c.face===p.face && Math.max(dx,dy)<.06;
                return Math.min(dx,dy)<.05 && Math.abs(Math.max(dx,dy)-1/8)<.04;
            });
        });
        if(candidates.length!==1)return false;
        const cards=view.cards.map(c=>c===candidates[0]?{...c,blind:true}:c);
        const corrected={...view,cards};
        if(this.history.missingReveals(corrected,pick).length)return false;
        frame.view=corrected;
        return true;
    }

    transition(input){
        this.gapProblem=null;
        this.awaitingMove=false;
        const change=undoUnplaced(this,input) ?? matchExpected(this,input) ?? super.transition(input);
        if(change?.frame){
            // A learned, newly unblocked top may still be dim in this image.
            // Keep the pre-pick state intact so another still can verify it.
            if(this.frame && !change.item && this.history?.original && !this.matched){
                const missing=this.history.missingReveals(change.frame.view,change.card?.value);
                if(missing.length && !this.history.canDefer(missing)){
                    const restored=missing.length===1 && this.restoreStackSite(change,missing[0][0]);
                    if(!restored && change.card)return null;
                }
            }
            return change;
        }
        const problem={};
        const group=checkGap(this,input,false,problem);
        if(group){
            this.awaitingMove=false;
            return group;
        }
        const late=this.awaitingMove ? null : this.lateReveal(input);
        if(late || !this.frame)return late;
        // All original checks have failed. Probes never mutate the verified
        // round, and a pending choice alone cannot authorize a pick.
        let recovered=checkGap(this,input,true,problem) ??
            followRepeat(this,input,this.pendingRepeat) ??
            (this.awaitingMove && (paidReveal(this,input) ?? paidBoardSource(this,input) ?? recoverPlainPick(this,input) ??
                singleBoardSource(this,input,repeatCandidates(this,input))));
        if(!recovered)recovered=recoverColorPair(this,input);
        if(!recovered)recovered=recoverStackTurn(this,input);
        if(!recovered){
            this.gapProblem=problem.failure;
            return null;
        }
        this.awaitingMove=false;
        if(recovered.repeatTray)input.repeatTray=recovered.repeatTray;
        return recovered;
    }

    lateReveal(input){
        const old=this.frame?.view, pick=this.picked, s=this.session;
        if(!old || !pick || input.spent?.length || old.tray.length!==input.tray.length ||
           old.tray.some((f,i)=>f!==input.tray[i]) || Math.abs(input.pitch-s.pitch)>4)return null;
        const frame=this.matched ? this.round.project({...input,pitch:s.pitch}) :
            {view:input,index:input.cards.map((_,i)=>i)};
        if(!frame)return null;
        const prior=this.beforePick.tray;
        const triple=prior.length===old.tray.length+2 && prior.filter(f=>f===pick.face).length===2 &&
            s.mayChangeColor;
        const dist=(a,b)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))/s.pitch;
        const tops=frame.view.cards.filter(c=>!c.parents.length);
        const extra=new Set(tops);
        const colors=s.world.colors;
        for(const a of old.cards){
            if(a.parents.length)continue;
            const matches=[...extra].filter(b=>a.reserve===b.reserve && dist(a,b)<.10);
            if(matches.length!==1)return null;
            const b=matches[0];
            if(a.face!==b.face){
                if(!triple || a.reserve || b.face<1 || b.face>16)return null;
                const id=s.token(a)-1;
                if(s.token(b)-1!==id || colors.fixed.has(id) || !colors.known.has(id) ||
                   !(a.marked && b.marked || colors.canChange(a.face,b.face)))return null;
            }
            extra.delete(b);
        }
        // Accept a late reveal under the pick, or the single known rotating
        // position already awaiting visual confirmation on this map.
        if(extra.size>4)return null;
        for(const b of extra){
            const expected=b.marked && this.history?.pendingReveal===s.token(b)-1;
            if(b.reserve || pick.reserve || (!expected && dist(b,pick)>=1 && !this.exposedFrame(pick,b,tops)) ||
               (dist(b,pick)<.10 && b.face===pick.face) ||
               tops.some(c=>c!==b && !c.reserve && dist(c,b)<.85))return null;
        }
        if(extra.size && this.history?.missingReveals(frame.view).length)return null;
        return {frame,revealed:extra.size>0};
    }

    advise(input,won=false){
        const result=super.advise(input,won);
        if(result){
            this.pendingRepeat=null;
            if(this.history?.pendingReveal!=null)
                result.risk='一处变色牌仍被遮挡，先按可见牌评分，确认后再保存地图。';
            // Only the observation that caused a transition may report it.
            const {expectedSteps,correctedTransfer,...verified}=result;
            this.verified=verified;
        }
        return result;
    }

    retry(input){
        const old=this.frame?.view;
        const conflict=input.spent?.includes('revive') && input.spent.includes('move_out');
        const failure=conflict ? {check:'tool'} : this.gapProblem;
        this.gapProblem=null;
        const repeats=this.awaitingMove ? repeatCandidates(this,input) : null;
        // A failed retry cannot erase an intervening tray observation.
        // A confirmed frame, scene change or tool action ends the probe.
        if(repeats || input.returned || input.spent?.length || input.pendingShuffle)
            this.pendingRepeat=repeats;
        const missing=old?.cards.filter(c=>!c.parents.length && !input.cards.some(n=>
            !n.parents.length && c.reserve===n.reserve &&
            Math.max(Math.abs(c.x-n.x),Math.abs(c.y-n.y))<this.session.pitch*.1)).length;
        const previousCount=old?.cards.filter(c=>!c.parents.length).length;
        const awaitingColor=this.history?.pendingReveal!=null;
        return {...this.verified,steps:this.steps,verifiedSteps:this.steps,outOfSync:true,
            index:null,item:null,usedItem:null,scores:input.cards.map(()=>null),scoreMode:null,
            previousCount,missing,awaitingColor,previousTrayCount:old?.tray.length,
            comparison:old ? {...comparePicks(this,input,repeats),...failure} : null,
            awaitingMove:this.awaitingMove,
            risk:this.awaitingMove ? '等待牌面稳定，自动核对取牌。' :
                awaitingColor ? '变色牌还在变化，暂时无法确认上一步。' :
                '无法根据当前底槽和牌面确认上一步。本局进度已保留。'};
    }
}

export const decide=createRunner(SnapshotHint);
