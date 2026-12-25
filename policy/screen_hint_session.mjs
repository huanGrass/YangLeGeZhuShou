// Manual play. A suggestion has no effect until the next stable observation
// identifies a unique transition of the board, reserve and tray together.
import {OpeningSession} from './screen_opening.mjs';
import {ScreenRound} from './screen_memory.mjs';
import {undoSingle} from './supply_undo_single.mjs';

const same = (a,b) => a.length===b.length && a.every((f,i)=>f===b[i]);
const tops = view => view.cards.filter(c=>!c.parents.length);
const reserve = view => view.cards.filter(c=>c.reserve).map(c=>c.face).sort();
const observationKey = input => JSON.stringify([input.cards,input.tray,input.items,
    input.undoFace,input.pendingShuffle,input.rules,input.colorFaces]);

function insert(tray,face) {
    const i=tray.indexOf(face);
    if (i<0) return [...tray,face];
    if (tray.lastIndexOf(face)!==i) return tray.filter(f=>f!==face);
    return [...tray.slice(0,i+1),face,...tray.slice(i+1)];
}

function transfer(tray,input) {
    if (tray.length<3 || !same(tray.slice(3),input.tray) ||
        !same(tray.slice(0,3).sort(),reserve(input))) return null;
    return tray.length===7 ? 'revive' : 'move_out';
}

// A replacement on a blind stack slides one eighth of a tile. Compare
// against stationary board tiles so a small shift of the capture cannot
// look like a pick. The last exposed tile may have lost its striped edge.
function stackMotion(old,now,pitch) {
    const motion=new Map(), drift=new Map(), pairs=[], anchors=[];
    if(!old.some(c=>c.blind) && !now.some(c=>c.blind))return {motion,drift};
    const near=(a,b)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<.35*pitch;
    for(const c of old){
        if(c.reserve)continue;
        const next=now.find(n=>!n.reserve && near(c,n));
        if(!next){
            if(c.stack?.remaining>1 || c.rim?.count>1)motion.set(c,'moving');
            continue;
        }
        if(next.face!==c.face)continue;
        if(c.blind || next.blind) pairs.push([c,next]);
        else anchors.push([next.x-c.x,next.y-c.y]);
    }
    const median=k=>anchors.length<2 ? 0 :
        anchors.map(d=>d[k]).sort((a,b)=>a-b)[Math.floor(anchors.length/2)];
    const x=median(0),y=median(1);
    for(const [c,next] of pairs){
        const dx=(next.x-c.x-x)/pitch,dy=(next.y-c.y-y)/pitch;
        const ax=Math.abs(dx),ay=Math.abs(dy);
        const depth=c.stack?.remaining??c.rim?.count;
        const left=next.stack?.remaining??next.rim?.count;
        const shrunk=depth!=null && left===depth-1;
        const direction=c.stack?.path?.[1]??(c.rim?.dx ? [c.rim.dx,0] : null);
        const along=direction ? dx*direction[0]+dy*direction[1] : Math.max(ax,ay);
        const across=direction ? Math.abs(dx*direction[1]-dy*direction[0]) : Math.min(ax,ay);
        if(Math.max(ax,ay)<.045 && !shrunk)motion.set(c,'still');
        else if(across<.045 && Math.abs(along-1/8)<.045 &&
            (along>=.10 || shrunk || depth==null || left==null))motion.set(c,'advanced');
        else {
            motion.set(c,'moving');
            // A short offset or one lost stripe is inconclusive. Never use
            // it as proof of a pick, even if it is the only matching stack.
            if(c.blind && next.blind && Math.max(ax,ay)<.075 &&
               Math.max(Math.abs(next.x-c.x),Math.abs(next.y-c.y))<.075*pitch &&
               (depth==null || left==null || Math.abs(depth-left)<=1))
                drift.set(next,c);
        }
    }
    return {motion,drift};
}

export class ManualSession extends OpeningSession {
    resume(previous,pendingShuffle) {
        this.lastPick=previous;
        this.policy=undoSingle(this.base,{preferStack:true,previous,pendingShuffle});
    }
    observe(view) {
        // Keep the exact IDs given to the policy, even if it suggested an
        // item, declined to pick, or the player chose a different column.
        this.observation=super.observe(view);
        return this.observation;
    }
    forgetLayout() {
        throw Error('剩余牌数与模板不符');
    }
    commit(card,item,hand) {
        const {v,index}=this.observation;
        if (card) {
            const a=v.cards[index.indexOf(card.index)].id;
            this.pending={v,a,card:card.value};
            this.confirm();
        }
        if (item) {
            // Reviving can hide the entire intermediate seven-tile frame.
            this.pending={v:card ? {...v,tray:hand} : v,a:item};
            this.confirm();
        }
    }
    commitGroup(steps) {
        // All these cards were available together. Use one legal tray path
        // for inventory accounting, never for underlay or undo inference.
        const view=this.observation.v;
        for(const {id,card,tray} of steps){
            this.pending={v:{...view,tray},a:id,card};
            this.confirm();
        }
        this.resume(null,false);
        this.world.colors.previous=null;
    }
}

export class HintSession {
    constructor(input,history=null,Player=ManualSession) {
        this.history=history;
        this.round=history?.round ?? new ScreenRound(input,input.pitch,new Map());
        this.matched=!!this.round.slots;
        this.session=new Player(this.round,input.pitch,{items:input.items});
        this.steps=0;
        this.beforePick=null;
        this.picked=null;
    }

    exposedFrame(pick,top,visible) {
        // A lower rotating tile can cover the upper one's orange foot.
        // Only the immediately adjacent, aligned, verified frame qualifies.
        const pitch=this.session.pitch;
        return !!(pick?.marked && top.marked && !pick.reserve && !top.reserve &&
            Math.abs(top.x-pick.x)<.10*pitch && Math.abs(pick.y-top.y-pitch)<.08*pitch &&
            !visible.some(c=>c!==top && !c.reserve &&
                Math.max(Math.abs(c.x-top.x),Math.abs(c.y-top.y))<.85*pitch));
    }

    project(input,pick=null,item=null) {
        const {round,session}=this;
        const pitch=session.pitch;
        const restored=item==='undo' ? session.lastPick.card : null;
        let frame;
        if (this.matched) {
            const taken=new Set(round.taken);
            if (pick && !pick.reserve) taken.add(pick.slot);
            if (restored && !restored.reserve) taken.delete(restored.slot);
            frame=round.project({...input,pitch},taken);
        } else {
            frame={view:input,index:input.cards.map((_,i)=>i)};
        }
        if (!frame || !this.frame) return frame;
        const near=(a,b,margin)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<pitch*margin;
        const at=(a,b)=>{
            if (a.reserve || b.reserve)
                return a.reserve && b.reserve && Math.round(a.x/pitch)===Math.round(b.x/pitch);
            return this.matched ? a.slot===b.slot : near(a,b,.10);
        };
        const old=tops(this.frame.view);
        const now=tops(frame.view);
        const moved=item==='revive' || item==='move_out';
        if (!this.matched && !pick && !restored && !moved && old.length!==now.length) return null;
        // Every surviving top must match. Only a verified triple in a
        // compatible ruleset can explain a change at a surviving position.
        for (const c of old) {
            if (c===pick || (c.reserve ? moved : item==='shuffle')) continue;
            if (restored && !restored.reserve && !c.reserve &&
                (this.matched ? round.slots[c.slot][3].includes(restored.slot) : near(c,restored,.96))) continue;
            if (restored && at(c,restored)) continue;
            if (!now.some(n=>at(n,c) && (n.face===c.face ||
                this.mayRecolor?.(c,n,pick,item,input)))) return null;
        }
        if (restored && !now.some(c=>at(c,restored) && c.face===restored.face)) return null;
        if (!moved && now.some(c=>c.reserve && !old.some(p=>at(p,c)) &&
            !(restored?.reserve && at(restored,c)))) return null;
        if (!this.matched && pick && !pick.reserve) {
            // With no depth map we need visible evidence of removal. New
            // board tops can only be exposed within the picked tile's span.
            if (now.some(c=>!c.reserve && !near(c,pick,1) && !old.some(p=>at(p,c)) &&
                !this.exposedFrame(pick,c,now) &&
                !(c.marked && this.history?.pendingReveal===session.token(c)-1))) return null;
        }
        return frame;
    }

    // A template can explicitly stack two tiles at the same site, or leave
    // a gap. Require exact support from the next layer, without overriding
    // measured motion, a reserve transfer, or another plausible source.
    mappedStack(input,card,shift) {
        if(!card.blind || card.reserve || card.stack || card.rim || input.spent?.length)return null;
        const frame=this.project(input,card);
        if(!frame)return null;
        const pitch=this.session.pitch;
        const next=tops(frame.view).filter(n=>n.blind && !n.reserve && !n.stack && !n.rim &&
            n.face===card.face && Math.max(Math.abs(n.x-card.x),Math.abs(n.y-card.y))<.30*pitch);
        if(next.length!==1)return null;
        const n=next[0], dx=(n.x-card.x)/pitch, dy=(n.y-card.y)/pitch;
        const still=shift==='still' && Math.max(Math.abs(dx),Math.abs(dy))<.025;
        const jump=shift==='moving' && Math.abs(Math.max(Math.abs(dx),Math.abs(dy))-.25)<.025 &&
            Math.min(Math.abs(dx),Math.abs(dy))<.025;
        if(!still && !jump)return null;
        if(this.matched){
            const a=this.round.slots[card.slot], b=this.round.slots[n.slot];
            if(!a?.[2] || !b?.[2] || !b[3].includes(card.slot) ||
                Math.abs((b[0]-a[0])/pitch-dx)>.025 || Math.abs((b[1]-a[1])/pitch-dy)>.025)return null;
        }else{
            // After the lightning payout a middle tile may be gone. Require a
            // visible jump along the original stack in its original direction.
            const r=this.session.remaining;
            if(!jump || !this.paid || !r?.template)return null;
            const live=c=>(r.buckets.get(r.locate(c))??[]).filter(j=>r.live[j]);
            const high=live(card),low=live(n);
            if(high.length!==1 || low.length!==1 || !r.shape.blockers[low[0]].includes(high[0]))return null;
            const mid=r.buckets.get(r.locate({x:(card.x+n.x)/2,y:(card.y+n.y)/2}));
            if(!mid?.some(j=>r.shape.blockers[j].includes(high[0]) && r.shape.blockers[low[0]].includes(j)))return null;
        }
        return frame;
    }

    transition(input) {
        this.awaitingMove=false;
        if (!this.frame) return {frame:this.project(input)};
        const previous=this.frame.view;
        const {tray}=previous;
        const now=tops(input), pitch=this.session.pitch;
        const {motion,drift}=stackMotion(tops(previous),now,pitch);
        const changing=[...motion.keys()].filter(c=>motion.get(c)!=='still');
        if (same(tray,input.tray)) {
            const item=input.spent?.includes('shuffle') ? 'shuffle' : null;
            // The stack and tray animations can finish in either order.
            // Never rebase the old stack centre on an intermediate frame.
            if(!item && changing.length && !(input.returned && !tray.length)){
                // Checkpoint replay calls transition directly. An identical
                // accepted scan can differ from its stabilized stack centres.
                if(observationKey(input)===this.stamp)return {frame:this.frame};
                this.awaitingMove=true;
                return null;
            }
            return {frame:this.project(input,null,item),item};
        }
        // A shuffle changes symbols on the board but the last unpaired
        // pick can still be undone. Verify its return against the new board.
        const restored=this.session.lastPick?.card;
        if (restored && !this.beforePick && input.spent?.includes('undo')) {
            const hand=tray.slice(),i=hand.lastIndexOf(restored.face);
            if(i<0)return null;
            hand.splice(i,1);
            if(!same(hand,input.tray))return null;
            const frame=this.project(input,null,'undo');
            if(!frame)return null;
            const old=tops(previous);
            for(const c of tops(frame.view)){
                if(![...old,restored].some(n=>n.face===c.face && n.reserve===c.reserve &&
                   Math.max(Math.abs(n.x-c.x),Math.abs(n.y-c.y))<this.session.pitch*.1))return null;
            }
            return {frame,item:'undo'};
        }
        if (this.beforePick && this.session.lastPick && same(this.beforePick.tray,input.tray)) {
            const prior=tops(this.beforePick), visible=tops(input);
            const margin=this.session.pitch*.13;
            if (prior.length!==visible.length || !prior.every(c=>visible.some(n=>
                c.face===n.face && c.reserve===n.reserve &&
                Math.max(Math.abs(c.x-n.x),Math.abs(c.y-n.y))<margin))) return null;
            return {frame:this.project(input,null,'undo'),item:'undo'};
        }
        const moved=transfer(tray,input);
        if (moved) return {frame:this.project(input,null,moved),item:moved};
        if (tray.length>=7) return null;
        const matches=[], repeats=[], mapped=[];
        const onlyDrift=changing.length>0 && changing.length===drift.size && !input.spent?.length;
        let unsettled=false;
        for (const [index,value] of previous.cards.entries()) {
            if (value.parents.length) continue;
            const hand=insert(tray,value.face);
            const item=hand.length===tray.length+1 ? transfer(hand,input) : null;
            if (!item && !same(hand,input.tray)) continue;
            const shift=motion.get(value);
            // The tray and a vacated board position can independently prove
            // an ordinary pick. Still require every other top to project.
            const boardPick=onlyDrift && !item && !value.blind && !value.reserve && !shift &&
                !now.some(n=>!n.reserve &&
                    Math.max(Math.abs(n.x-value.x),Math.abs(n.y-value.y))<.10*pitch);
            if(input.confirmPick==null && (changing.length>1 ||
               changing.length===1 && changing[0]!==value || shift && shift!=='advanced')){
                unsettled=true;
                if(!item && shift && (changing.length===0 || changing.length===1 && changing[0]===value)){
                    const frame=this.mappedStack(input,value,shift);
                    if(frame)mapped.push({frame,card:{index,value},item,hand});
                }
                if(!boardPick)continue;
            }
            const frame=this.project(input,value,item);
            if(!frame)continue;
            if(boardPick){
                // Keep the last verified stack centres and depths. Otherwise
                // their return to normal looks like a second slide.
                const cards=frame.view.cards.map((c,i)=>{
                    const prior=drift.get(input.cards[frame.index[i]]);
                    return prior ? {...c,x:prior.x,y:prior.y,stack:prior.stack,rim:prior.rim} : c;
                });
                frame.view={...frame.view,cards};
            }
            const change={frame,card:{index,value},item,hand};
            // Only old checkpoints contain an explicit choice.
            if(input.confirmPick===index)return change;
            const unchanged=!shift && (value.reserve || !this.matched) &&
                now.some(n=>!!n.reserve===!!value.reserve && n.face===value.face &&
                    Math.max(Math.abs(n.x-value.x),Math.abs(n.y-value.y))<.10*pitch);
            (unchanged ? repeats : matches).push(change);
        }
        // A visible displacement or disappearance outranks an unchanged
        // lookalike. Without a unique source, retain the last confirmed frame.
        if(!matches.length && !repeats.length && mapped.length===1)return mapped[0];
        if(matches.length===1 && !mapped.length)return matches[0];
        if(!matches.length && !unsettled && repeats.length===1)return repeats[0];
        this.awaitingMove=unsettled || repeats.length>0 || matches.length>1;
        return null;
    }

    finish() {
        const view=this.frame?.view;
        if (!view || view.tray.length!==2 || tops(view).length!==1) return null;
        const [last]=tops(view);
        if (!view.tray.every(f=>f===last.face)) return null;
        return this.advise({cards:[],tray:[],items:this.session.items},true);
    }

    advise(input,won=false) {
        const stamp=observationKey(input);
        if (stamp===this.stamp) {
            this.awaitingMove=false;
            return {...this.result,usedItem:null,recovered:0};
        }
        const change=this.transition(input);
        if (!change?.frame) return null;
        const {frame,card,item,hand,gap}=change;
        const s=this.session;
        const previous=this.frame?.view;
        const undo=item==='undo' ? s.lastPick.card : null;
        if (!this.matched && !this.steps && !card && !item && (input.undoFace || input.pendingShuffle)) {
            // A segment may start just after a missed action. Zero cannot be
            // the ID of an observed board tile or a reserve column.
            const previous=input.undoFace ? {id:0,face:input.undoFace} : null;
            s.resume(previous,input.pendingShuffle);
        }
        if(gap){
            s.commitGroup(gap);
            this.steps+=gap.length;
            this.beforePick=this.picked=null;
            if(this.history)this.history.grouped=true;
        }else if (card || item) {
            this.beforePick=card && !item ? this.frame.view : null;
            this.picked=card && !item ? card.value : null;
            s.commit(card,item,hand);
            if (card) this.steps++;
            if (item==='undo') this.steps--;
        }
        this.frame=frame;
        s.pending=null;
        for (const key of Object.keys(s.items)) s.items[key]=input.items[key] ? 1 : 0;
        if (item) s.items[item]=0;
        const scores=Array(input.cards.length).fill(null);
        const h=this.history;
        if (card || undo || change.revealed || gap) h?.verify(frame.view);
        const action=s.decide(frame.view,scores,frame.index);
        h?.update(previous,frame.view,card?.value,undo,won,s.world?.evidence(frame.view),change.revealed || !!gap);
        this.stamp=stamp;
        this.result={
            index:typeof action==='number' ? frame.index[action] : null,
            item:typeof action==='string' ? action : null,
            scores,scoreMode:s.scoreMode,matched:!!h?.prior,known:h?.known??0,covered:h?.covered??0,
            learning:!!h?.file,complete:this.matched||!!h?.complete,prior:h?.prior??0,issue:h?.issue,
            steps:this.steps,cleared:s.cleared,recalled:s.recalled,usedItem:item,
            recovered:gap?.length??0
        };
        return this.result;
    }
}
