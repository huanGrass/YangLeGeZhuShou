import {assessLayers,rewardLayers} from './screen_layers.mjs';
import {GoldMemory, hasLightningEdge} from './screen_gold_memory.mjs';
// Score an observed board using its confirmed history and remaining items.
import {createRunner} from './screen_hint.mjs';
import {HintSession,ManualSession} from './screen_hint_session.mjs';
import {undoSingle} from './supply_undo_single.mjs';
import {supplyGoldForShape} from './screen_gold.mjs';
import {protect} from './tray_routes.mjs';
import {forecastExit,probeAtFour} from './tray_forecast.mjs';
import {compareExits} from './supply_escape.mjs';
import {rememberColumns,review} from './template_review.mjs';
import {WorldPlan} from './screen_world.mjs';
import {SnapshotCheckpoint} from './snapshot_checkpoint.mjs';
import {RevealBook,plan,checkBatch,commitBatch,checkGap} from './snapshot_sequence.mjs';

const settings=JSON.parse(host('module','supply_settings.json'));
const preset=settings.general_v2;
const ordinary={...settings[preset.ordinary],wideBeam:true};
const mapped={...ordinary,width:36,discount:.96,cost:2,deferLeaves:true};
const mappedOrdinary={...mapped,transfer:{at:132,cost:48}};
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
const gold={...settings[preset.gold],...settings.general_v3.gold,wideBeam:true,
    afterReward:{...ordinary,width:28,discount:.96,cost:2,late:specialLate,rebalance},
    reward:preset.reward,chase:settings.gold_route};
const firstGold={...gold,width:30,discount:.96,cost:2,guard:31,afterReward:firstBoard};

import {applyStructure,Remaining} from './screen_structure.mjs';

// Without a verified daily template, infer special rules from visible evidence.
function specialMode(view) {
    if (view.tray.includes(17) || view.cards.some(c=>c.face===17 || hasLightningEdge(c)))
        return 'gold';
    if (view.cards.some(c=>c.marked && !c.reserve && !c.parents.length))return 'color';
    return null;
}

class PlaySession extends ManualSession {
    constructor(round,pitch,options) {
        super(round,pitch,{...options,maxFace:17});
        this.collected=0;
        this.detected=null;
        this.resume(null,false);
    }
    resume(previous,pendingShuffle) {
        this.lastPick=previous;
        const player=this;
        const engine={
            memory:this.base.memory,
            decide:(v,_,report)=>this.activeGold ? this.goldPolicy.decide(v,report) :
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
                const a=ranked.decide(planned,(values,kind)=>{scores=values.slice();mode=kind;});
                scores.length=v.cards.length;
                const choice=review(this,planned,a);
                const result=protect(planned,this.base.memory,choice,scores);
                if(this.mappedOrdinary || this.mappedColor) {
                    forecastExit(planned,this.base.memory,result,this.mappedColor ? this.world.colors : null);
                }
                if(this.mappedColor || this.remaining?.template)
                    probeAtFour(planned,this.base.memory,result);
                if(this.mappedOrdinary || (this.mappedColor && this.world.colors.remaining<=1) ||
                   this.remaining?.template)
                    compareExits(planned,this.base.memory,result,scores);
                if(planned!==observed && result.checked && result.hidden && v.tray.length===5)
                    result.risk='此步依赖暗牌，请先核对盲堆色边，取一张后重新截图。';
                if(this.activeGold && result.checked && result.action===null){
                    const attempt=this.goldMap.lastChance(observed,this.remaining && this.base.memory);
                    if(attempt!==null){
                        result.action=attempt;
                        result.risk='没有确定三消，试探有风险。只取这张，再截图核对。';
                    }
                }
                if(evidence?.doubt && result.checked && result.hidden && v.tray.length===5)
                    result.risk='领奖后原位可能还有一层。取一张后先截图，确认暗牌已露出。';
                this.check=result;
                const chosen=v.cards.findIndex(c=>c.id===result.action);
                const probe=chosen>=0 && result.checked && !result.routes && !!result.risk;
                if (probe) {
                    // Scores for other speculative moves are not verified exits.
                    scores.fill(null);
                } else if (result.routes) {
                    // Never show a tempting score for a route rejected here.
                    for (let i=0;i<scores.length;i++)
                        if (result.routes.get(v.cards[i].id)!==result.hidden) scores[i]=null;
                }
                // The exact endgame and bonus planners can choose directly,
                // without running the scoring beam. Do not invent a score.
                if (chosen>=0 && !Number.isFinite(scores[chosen])) {
                    const observed=this.base.memory.pressure(v);
                    scores[chosen]=observed[chosen];
                    mode='pressure';
                }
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
            this.world?.colors.known.size===24;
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
            this.goldMap??=new GoldMemory(this.round,view.pitch??this.pitch,this.world?.stacks);
            this.goldMap.observe(view,index);
            if(this.world)this.world.stacks=this.goldMap.stacks.archive;
        }
        applyStructure(this,view,obs);
        if(this.activeGold){
            if(!this.complete){
                const memory=this.base.memory,prior=memory.pressure;
                memory.pressure=(current=v)=>this.goldMap.adjust(current,prior.call(memory,current));
            }
            const options=this.goldMap.startedComplete ? gold :
                this.estimateDepth || this.remaining?.estimateDepth ? firstGold : {...gold,afterReward:null};
            this.goldPolicy??=supplyGoldForShape(this.base.memory.shape,options,[],null,this.base);
        } else if(this.mappedColor){
            const colors=this.world.colors;
            const priority=colors.rotatingPriority(v,this.totals);
            this.base.options=priority ? {...rotatingColor,rotation:priority} :
                colors.remaining>1 ? rotatingColor : mappedColor;
        } else this.base.options=this.estimateDepth ? firstBoard :
            this.mode==='color' ? color : this.mappedOrdinary ? mappedOrdinary : ordinary;
        return obs;
    }
    decide(view,scores,index) {
        // Full learned maps reuse the pressure function on the next frame.
        const memory=this.base.memory,original=memory.pressure;
        try{
            return super.decide(view,scores,index);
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
        const mode=history?.original?.cloud?.mode??input.resumeMode;
        if(mode==='color' || mode==='gold')this.session.detected=mode;
    }
    mayRecolor(old,now,pick,item,input){
        const s=this.session,hand=this.frame.view.tray;
        if(!pick || item || old.reserve || now.reserve || !s.mayChangeColor ||
            input.tray.length!==hand.length-2 ||
            hand.filter(f=>f===pick.face).length!==2)return false;
        return ((old.marked && now.marked && old.face<=16 && now.face<=16) ||
            s.world.colors.canChange(old.face,now.face)) &&
            !s.world.colors.fixed.has(s.token(old)-1);
    }
    pendingBonus() {
        // The tenth timed card can reach the tray one capture before the
        // payout. Only an actually verified timed pick qualifies.
        const hand=this.frame?.view.tray, previous=this.beforePick?.tray;
        if (this.paid || this.session.collected!==10 || !hand?.length || !previous ||
            this.picked?.face!==17 || !(this.picked.gold>=1 && this.picked.gold<=4) ||
            this.picked.reserve || this.picked.parents.length) return false;
        const expected=[...previous,17];
        const rest=expected.filter(f=>f===17).length===3 ? expected.filter(f=>f!==17) : expected;
        return rest.length===hand.length && rest.slice().sort((a,b)=>a-b)
            .every((f,i)=>f===hand.slice().sort((a,b)=>a-b)[i]);
    }
    bonusEvidence(input) {
        const delayed=this.pendingBonus();
        // Do not count a second pick if the tenth one is already verified.
        if (this.paid || (!delayed && this.session.collected!==9) || input.tray.length || !this.frame ||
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
        if (!rest.length && gone.length>1) quota.set(gone.find(c=>c!==timer).face,3);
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
        fresh.session.collected=10;
        fresh.session.base.memory.paid=true;
        fresh.session.cleared=cleared;
        if(remaining.template){
            // A known triple stays known after re-anchoring. If the tray
            // emptied on the tenth pick, the bonus chooses an unknown kind.
            const before=this.session,after=fresh.session,groups=new Set(rest);
            after.totals=before.totals.slice();
            if(triple)after.totals[17]+=3;
            for(const face of groups)after.totals[face]+=3;
            after.reserveOrder=before.reserveOrder;
            // Keep a buried reserve only if it could not have been removed
            // and the same top is still present. Allocate fresh local IDs.
            if(groups.size)for(const c of input.cards){
                if(!c.reserve)continue;
                const key=Math.round(c.x/after.pitch),list=before.columns.get(key);
                if(list?.length===2 && list[1]?.face===c.face && list[0] &&
                   !groups.has(list[0].face))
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
            ...(waiting ? {index:null,item:null,scores:r.scores.map(()=>null),awaitingMove:true} : {}),
            cloudMap:this.history?.original?.cloud,
            checked:!waiting && !!s.check?.checked,risk:waiting ? '等待闪电奖励结束。' : s.check?.risk,rerouted:!!s.check?.changed,
            paid:!!this.paid,visibleStacks:s.goldMap?.stacks.status()??[],
            issue:issue??r.issue,
            collected:s.collected};
    }
}

// Each observation here is supplied by a separate press of the screenshot
// button. A second view of a settling board never records another pick.
class SnapshotHint extends PlayHint {
    static Checkpoint=SnapshotCheckpoint;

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
        const change=super.transition(input);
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
        const group=checkGap(this,input);
        if(group){
            this.awaitingMove=false;
            return group;
        }
        return this.awaitingMove ? null : this.lateReveal(input);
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
            if(this.history?.pendingReveal!=null)
                result.risk='一处变色牌仍被遮挡，先按可见牌评分，确认后再保存地图。';
            this.verified=result;
        }
        return result;
    }

    retry(input){
        const old=this.frame?.view;
        const missing=old?.cards.filter(c=>!c.parents.length && !input.cards.some(n=>
            !n.parents.length && c.reserve===n.reserve &&
            Math.max(Math.abs(c.x-n.x),Math.abs(c.y-n.y))<this.session.pitch*.1)).length;
        const previousCount=old?.cards.filter(c=>!c.parents.length).length;
        const awaitingColor=this.history?.pendingReveal!=null;
        return {...this.verified,steps:this.steps,verifiedSteps:this.steps,outOfSync:true,
            index:null,item:null,usedItem:null,scores:input.cards.map(()=>null),scoreMode:null,
            previousCount,missing,awaitingColor,previousTrayCount:old?.tray.length,
            awaitingMove:this.awaitingMove,
            risk:this.awaitingMove ? '等待牌面稳定，自动核对取牌。' :
                awaitingColor ? '变色牌还在变化，暂时无法确认上一步。' :
                '无法根据当前底槽和牌面确认上一步。本局进度已保留。'};
    }
}

export const decide=createRunner(SnapshotHint);
