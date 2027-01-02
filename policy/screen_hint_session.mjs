// Manual play. A suggestion has no effect until the next stable observation
// identifies a unique transition of the board, reserve and tray together.
import {OpeningSession} from './screen_opening.mjs';
import {ScreenRound} from './screen_memory.mjs';
import {undoSingle} from './supply_undo_single.mjs';

const same = (a,b) => a.length===b.length && a.every((f,i)=>f===b[i]);
const tops = view => view.cards.filter(c=>!c.parents.length);
const reserve = view => view.cards.filter(c=>c.reserve).map(c=>c.face).sort();
const depthOf = c => c.stack?.remaining ?? c.rim?.count;
// A projection can disambiguate the axis, never the movement itself.
// oneStep still checks both the raw and camera-relative displacement.
const directionOf = c => c.mappedStep ?? c.stack?.path?.[1] ?? (c.rim?.dx ? [c.rim.dx,0] : null);
const observationKey = input => JSON.stringify([input.cards,input.tray,input.items,
    input.undoFace,input.pendingShuffle,input.rules,input.colorFaces,input.reviveUncertain,
    input.reviveUncertain && input.dimmedItems]);

export function insert(tray,face) {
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

// A known stack axis allows some transverse measurement error, but
// forward travel must dominate. An unknown axis keeps the narrower band.
function oneStep(dx,dy,dir) {
    const along=dir ? dx*dir[0]+dy*dir[1] : Math.max(Math.abs(dx),Math.abs(dy));
    const across=dir ? Math.abs(dx*dir[1]-dy*dir[0]) : Math.min(Math.abs(dx),Math.abs(dy));
    return Math.abs(along-1/8)<.045 && across<(dir ? .065 : .045) && 2*across<=along;
}

// A replacement on a blind stack slides one eighth of a tile. Compare
// against stationary board tiles so a small shift of the capture cannot
// look like a pick. The last exposed tile may have lost its striped edge.
function stackMotion(old,now,pitch,contenders=null,transfer=false) {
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
        // Only an unmapped site needs the next scan to identify a stack.
        // A projected ordinary top remains a reference for camera motion.
        const nextBlind=c.slot==null ? next.blind : c.blind;
        if(c.blind || nextBlind) pairs.push([c,next,nextBlind]);
        else anchors.push([next.x-c.x,next.y-c.y]);
    }
    const median=k=>anchors.length<2 ? 0 :
        anchors.map(d=>d[k]).sort((a,b)=>a-b)[Math.floor(anchors.length/2)];
    const x=median(0),y=median(1);
    for(const [c,next,nextBlind] of pairs){
        const dx=(next.x-c.x-x)/pitch,dy=(next.y-c.y-y)/pitch;
        const ax=Math.abs(dx),ay=Math.abs(dy);
        const depth=depthOf(c), left=depthOf(next);
        const lost=depth==null || left==null ? 0 : depth-left;
        const still=Math.max(ax,ay)<.045 && lost!==1;
        const offset=Math.max(Math.abs(next.x-c.x),Math.abs(next.y-c.y))/pitch;
        // A stack that cannot explain the tray only needs to match its
        // existing site. Never turn its offset into evidence for a pick.
        const candidate=contenders?.has(c);
        const tolerance=!candidate && depth===left ? .10 : .075;
        // Keep even sub-threshold shifts tied to the last verified centre.
        // Several small readings can otherwise swallow a real 1/8 slide.
        // A stripe count alone says nothing about motion at a fixed site.
        const fixed=!ax && !ay && !offset;
        // A verified tray-only transfer may obscure the stripes. Require
        // both measurements to be shorter than the shortest legal slide.
        if(transfer && (c.blind!==nextBlind || depth!==left) &&
           Math.max(ax,ay,offset)<1/8-.045){
            drift.set(next,c);
            motion.set(c,'drift');
        }else if(c.blind && nextBlind && Math.max(ax,ay,offset)<tolerance &&
           (fixed || Math.abs(lost)<=1) && (ax || ay || lost)){
            drift.set(next,c);
            motion.set(c,still?'still':'drift');
        }else if(still)motion.set(c,'still');
        else if(!candidate)motion.set(c,'moving');
        else {
            const dir=directionOf(c);
            // Neither a pan nor a short offset already seen on the last
            // verified board is a new step. Count stripes only for a
            // borderline correction below, never as proof of a clear slide.
            const prior=contenders.get(c);
            const repeated=prior && Math.max(ax,ay)<.10 &&
                Math.max(Math.abs(next.x-prior.x),Math.abs(next.y-prior.y))<.045*pitch;
            const slide=!repeated && oneStep(dx,dy,dir) &&
                oneStep((next.x-c.x)/pitch,(next.y-c.y)/pitch,dir);
            motion.set(c,slide?'advanced':'moving');
        }
    }
    return {motion,drift,pan:[x,y]};
}

// A stable, unchanged board can correct an initially misplaced centre or
// an undercounted stripe. Use it only to resolve a single ambiguous slide.
// Both origins must see forward travel outside the jitter band. The newer
// reading must independently show a full step and exactly one fewer layer.
function correctedSlide(frame,index,now,pitch,pan) {
    if(!frame.reading)return false;
    const old=frame.view.cards[index], ref=frame.reading.cards[frame.index[index]];
    const dir=directionOf(old);
    if(!old.blind || !dir || !ref?.blind || ref.face!==old.face ||
       !same(dir,directionOf(ref)??[]) ||
       Math.max(Math.abs(ref.x-old.x),Math.abs(ref.y-old.y))>=.075*pitch ||
       (ref.x===old.x && ref.y===old.y && depthOf(ref)===depthOf(old)))return false;
    const near=now.filter(n=>!n.reserve &&
        Math.max(Math.abs(n.x-old.x),Math.abs(n.y-old.y))<.35*pitch);
    if(near.length!==1)return false;
    const [next]=near, left=depthOf(next);
    if(!next.blind || next.face!==old.face || depthOf(ref)!==left+1 ||
       !(depthOf(old)===left || depthOf(old)===left+1))return false;
    const [u,v]=dir;
    // A common shift of the capture must not turn jitter into a pick.
    const plausible=(x,y)=>{
        const travel=c=>((x-c.x)*u+(y-c.y)*v)/pitch;
        const across=c=>Math.abs((x-c.x)*v-(y-c.y)*u)/pitch;
        return travel(old)>=.075 && travel(old)<.20 && across(old)<.075 &&
            Math.abs(travel(ref)-1/8)<.045 && across(ref)<.045;
    };
    return plausible(next.x,next.y) && plausible(next.x-pan[0],next.y-pan[1]);
}

// Project the raw observation first. Only after every surviving top has
// matched can we discard noise. Keep the original input order for replay,
// even when the template has omitted covered cards or added slot IDs.
function steadyStacks(change,input,drift) {
    const {frame}=change;
    if(!frame || !drift.size)return change;
    const stable=input.cards.slice();
    const cards=frame.view.cards.map((c,i)=>{
        const j=frame.index[i], prior=drift.get(input.cards[j]);
        if(!prior)return c;
        const site={x:prior.x,y:prior.y};
        if(prior.blind!==c.blind || (depthOf(prior)!=null && depthOf(prior)!==depthOf(c))){
            site.blind=prior.blind;
            site.stack=prior.stack;
            site.rim=prior.rim;
        }
        stable[j]={...input.cards[j],...site};
        return {...c,...site};
    });
    frame.view={...frame.view,cards};
    return {...change,stable};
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
    commitGroup(steps,item,hand,transferAt=steps.length) {
        // Use a verified tray path for inventory accounting. Only a proven
        // second layer can change the set of cards within the group.
        const view=this.observation.v;
        for(let i=0;i<=steps.length;i++){
            if(item && i===transferAt){
                this.pending={v:{...view,tray:hand},a:item};
                this.confirm();
            }
            if(i===steps.length)break;
            const {id,card,tray,cards=view.cards}=steps[i];
            this.pending={v:{...view,tray,cards},a:id,card};
            this.confirm();
        }
        // Only the unique post-transfer path proves the last undo target.
        const last=transferAt<steps.length && this.lastPick;
        this.resume(last ? {id:last.id,face:last.card.face} : null,false);
        if(last)this.lastPick=last;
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

    // A newly visible column must be part of the row recorded before
    // the second transfer. Its face and column are independent evidence.
    revealsReserve(old,now,pick,input) {
        const row=this.buriedRow, pitch=this.session.pitch;
        if(!pick?.reserve || !row?.length || input.spent?.length || input.pendingShuffle ||
           input.items.move_out || input.items.revive ||
           Math.abs(input.pitch-pitch)>4)return false;
        const prior=old.filter(c=>c.reserve), seen=now.filter(c=>c.reserve);
        const matches=(a,b)=>a.face===b.face && Math.abs(a.x-b.x)<.08*pitch &&
            Math.abs(a.y-b.y)<.25*pitch;
        if(prior.length>1){
            // A triple can expose a lower column while another top
            // survives. project() already verified all surviving tops.
            const tray=this.frame.view.tray;
            if(!this.session.activeGold || this.session.items.move_out || this.session.items.revive ||
               input.reviveUncertain || input.returned ||
               tray.length!==input.tray.length+2 || !same(insert(tray,pick.face),input.tray) ||
               seen.length!==prior.length || seen.some(c=>Math.abs(c.x-pick.x)<.35*pitch))return false;
            const added=seen.filter(c=>!prior.some(t=>Math.abs(c.x-t.x)<.35*pitch));
            return added.length===1 && row.filter(c=>matches(c,added[0])).length===1 &&
                prior.every(c=>c===pick || seen.some(t=>matches(c,t)));
        }
        if(row.length!==seen.length || now.length-seen.length!==old.length-1)return false;
        const rest=new Set(seen);
        for(const c of row){
            const peers=[...rest].filter(t=>matches(c,t));
            if(peers.length!==1)return false;
            rest.delete(peers[0]);
        }
        return true;
    }

    project(input,pick=null,item=null,surface=null) {
        const {round,session}=this;
        const pitch=session.pitch;
        const restored=item==='undo' ? session.lastPick.card : null;
        let frame;
        if (this.matched) {
            const taken=new Set(round.taken);
            if (pick && !pick.reserve) taken.add(pick.slot);
            if (restored && !restored.reserve) taken.delete(restored.slot);
            frame=round.project({...input,pitch},taken,surface);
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
            !(restored?.reserve && at(restored,c))) && !this.revealsReserve(old,now,pick,input)) return null;
        if(pick?.reserve && !moved &&
           old.filter(c=>!c.reserve).length!==now.filter(c=>!c.reserve).length)return null;
        if (!this.matched && pick && !pick.reserve) {
            // With no depth map we need visible evidence of removal. New
            // board tops can only be exposed within the picked tile's span.
            if (now.some(c=>!c.reserve && !near(c,pick,1) && !old.some(p=>at(p,c)) &&
                !this.exposedFrame(pick,c,now) &&
                !(c.marked && this.history?.pendingReveal===session.token(c)-1))) return null;
        }
        return frame;
    }

    stationaryBackground(input,from,to) {
        const {pitch}=this.session;
        if(this.frame.reading || this.frame.passive || input.pendingShuffle || input.returned ||
           input.reviveUncertain || input.confirmPick!=null || input.colorFaces?.length ||
           !Number.isFinite(input.pitch) || Math.abs(input.pitch-pitch)>.02*pitch ||
           !from.face || from.marked || to.marked || from.gold || to.gold)return false;
        const prior=this.frame.view, old=tops(prior), now=tops(input);
        if(old.length!==now.length || input.tray.length>=7 ||
           Object.keys(prior.items).some(k=>!!prior.items[k]!==!!input.items[k]))return false;
        const at=(a,x,y)=>Math.max(Math.abs(a.x-x),Math.abs(a.y-y))<.025*pitch;
        const rest=new Set(now);
        rest.delete(to);
        let anchors=0;
        for(const c of old){
            if(c===from)continue;
            const peers=[...rest].filter(n=>!!n.reserve===!!c.reserve && !!n.blind===!!c.blind &&
                n.face===c.face && at(n,c.x,c.y));
            if(peers.length!==1)return false;
            rest.delete(peers[0]);
            if(!c.blind && !c.reserve)anchors++;
        }
        return rest.size===0 && anchors>=2;
    }

    // After a confirmed payout an unmeasured stack may skip one site.
    // Require a straight run of confirmed picks, a stationary background
    // and the exact two-step displacement already checked by mappedStack.
    paidStackJump(input,from,to) {
        const {goldMap:map,remaining,pitch}=this.session;
        if(!map?.after || map.startedComplete || !remaining.path || !this.history?.file ||
           !this.stationaryBackground(input,from,to))return false;
        const at=(a,x,y)=>Math.max(Math.abs(a.x-x),Math.abs(a.y-y))<.025*pitch;
        // Use observed picks only. A predicted path or the previous hint
        // cannot establish the axis, its direction or the skipped layer.
        const u=Math.round((to.x-from.x)*4/pitch), v=Math.round((to.y-from.y)*4/pitch);
        const step=(c,k)=>at(c,from.x+k*u*pitch/8,from.y+k*v*pitch/8);
        let expected=-2;
        for(const c of map.taken){
            if(!c.blind || c.reserve)continue;
            if(step(c,0) || step(c,1) || step(c,2))return false;
            if(!step(c,-2) && !step(c,-1))continue;
            const dir=directionOf(c);
            if(!step(c,expected) || (dir && (dir[0]!==u || dir[1]!==v)))return false;
            expected++;
        }
        return expected===0;
    }

    // A template can explicitly stack two tiles at the same site, or leave
    // a gap. Require exact support from the next layer, without overriding
    // measured motion, a reserve transfer, or another plausible source.
    mappedStack(input,card,shift) {
        if(card.reserve || card.stack || card.rim || input.spent?.length)return null;
        const frame=this.project(input,card);
        if(!frame)return null;
        const {pitch,remaining:r}=this.session;
        const next=tops(frame.view).filter(n=>n.blind && !n.reserve &&
            n.face===card.face && Math.max(Math.abs(n.x-card.x),Math.abs(n.y-card.y))<.30*pitch);
        if(next.length!==1)return null;
        const n=next[0], dx=(n.x-card.x)/pitch, dy=(n.y-card.y)/pitch;
        const still=shift==='still' && Math.max(Math.abs(dx),Math.abs(dy))<.025;
        const jump=shift==='moving' && Math.abs(Math.max(Math.abs(dx),Math.abs(dy))-.25)<.025 &&
            Math.min(Math.abs(dx),Math.abs(dy))<.025;
        // A hole left by the reward can hide the stripes until the next
        // top appears. Only the original stack can explain that change.
        if(!card.blind || n.stack || n.rim){
            if(!jump || this.matched || !this.paid || !r?.template ||
               !this.stationaryBackground(input,card,n) || !r.blindJump(this.session,card,n))return null;
        }
        if(!this.matched && this.paid && shift==='moving' &&
           Math.abs(Math.abs(dx)-.125)<.025 && Math.abs(Math.abs(dy)-.125)<.025){
            return r?.template && this.stationaryBackground(input,card,n) &&
                r.blindTurn(this.session,card,n) ? frame : null;
        }
        if(!still && !jump)return null;
        if(this.matched){
            const a=this.round.slots[card.slot], b=this.round.slots[n.slot];
            if(!a?.[2] || !b?.[2] || !b[3].includes(card.slot) ||
                Math.abs((b[0]-a[0])/pitch-dx)>.025 || Math.abs((b[1]-a[1])/pitch-dy)>.025)return null;
        }else{
            // After the lightning payout a middle tile may be gone. Require a
            // visible jump along the original stack in its original direction.
            if(!jump || !this.paid || !r)return null;
            if(!r.template)return this.paidStackJump(input,card,n) ? frame : null;
            const live=c=>(r.buckets.get(r.locate(c))??[]).filter(j=>r.live[j]);
            const high=live(card),low=live(n);
            if(high.length!==1 || low.length!==1 || !r.shape.blockers[low[0]].includes(high[0]))return null;
            const mid=r.buckets.get(r.locate({x:(card.x+n.x)/2,y:(card.y+n.y)/2}));
            if(!mid?.some(j=>r.shape.blockers[j].includes(high[0]) && r.shape.blockers[low[0]].includes(j)))return null;
        }
        return frame;
    }

    // The exact tray and reserve were matched before entering this path.
    // Also require physical evidence of the target leaving the surface.
    // Stack slides, same-face replacements and recolouring still need the
    // independent disambiguation in transition().
    expectedPick(input,step) {
        const [{card:value,index}]=step.path;
        const old=tops(this.frame.view), now=tops(input), pitch=this.session.pitch;
        if(this.frame.view.cards[index]!==value || depthOf(value)>1)return null;
        if(step.tray.length<this.frame.view.tray.length && this.session.mayChangeColor &&
           (this.session.world?.colors.faces.size || old.some(c=>c.marked)))return null;
        if(now.some(n=>n.face===value.face && (value.reserve ?
            n.reserve && Math.round(n.x/pitch)===Math.round(value.x/pitch) :
            !n.reserve && Math.max(Math.abs(n.x-value.x),Math.abs(n.y-value.y))<.35*pitch)))return null;
        const frame=this.project(input,value,null,step.surface);
        if(!frame)return null;
        const {motion,drift}=stackMotion(old,now,pitch);
        if([...motion.values()].includes('moving'))return null;
        return steadyStacks({frame,card:{index,value},hand:step.tray},input,drift);
    }

    transition(input) {
        this.awaitingMove=false;
        if (!this.frame) return {frame:this.project(input)};
        const previous=this.frame.view;
        const {tray}=previous;
        const old=tops(previous), now=tops(input), pitch=this.session.pitch;
        if (same(tray,input.tray)) {
            const item=input.spent?.includes('shuffle') ? 'shuffle' : null;
            if(item)return {frame:this.project(input,null,item),item};
            const {motion,drift}=stackMotion(old,now,pitch,null,this.frame.transfer);
            const states=[...motion.values()];
            if(drift.size && !input.spent?.length && !states.includes('moving')){
                const frame=this.project(input);
                // A newly uncovered tile can finish brightening after the
                // tray settles. Require the same proof as a noise-free scan.
                const change=frame ? {frame} : this.lateReveal?.(input);
                if(change)return steadyStacks(change,input,drift);
            }
            // The stack and tray animations can finish in either order.
            // Never rebase the old stack centre on an intermediate frame.
            if(states.some(state=>state!=='still') && !(input.returned && !tray.length)){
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
        if (moved) {
            // Only the tray and reserve changed. A small stack offset during
            // the transfer must not shorten the next real slide.
            const frame=this.project(input,null,moved);
            if(!frame)return null;
            const {motion,drift}=stackMotion(old,now,pitch,null,true);
            if([...motion.values()].includes('moving')){
                this.awaitingMove=true;
                return null;
            }
            // A repeat of this raw capture must still match on restart.
            if(drift.size)frame.transfer=true;
            return steadyStacks({frame,item:moved},input,drift);
        }
        if (tray.length>=7) return null;
        // First constrain by the exact tray order, including triple removal.
        // A vacated board site or a new top face can identify the source
        // without treating any same-symbol stack as a possible slide.
        const choices=[], visible=[];
        const agreesWithButtons=item=>!input.spent?.length ||
            (item && input.spent.length===1 && input.spent[0]===item);
        for (const [index,value] of previous.cards.entries()) {
            if (value.parents.length) continue;
            const hand=insert(tray,value.face);
            const item=hand.length===tray.length+1 ? transfer(hand,input) : null;
            if (!item && !same(hand,input.tray)) continue;
            const choice={card:{index,value},hand,item};
            choices.push(choice);
            // A revival can hide the seventh pick. The exact split above
            // still identifies a missing board tile. A covered reserve
            // column, however, cannot prove that its old top was picked.
            if(input.confirmPick!=null || !agreesWithButtons(item) ||
                (item && (value.reserve || value.blind)))continue;
            const next=now.find(n=>value.reserve ?
                n.reserve && Math.round(n.x/pitch)===Math.round(value.x/pitch) :
                !n.reserve && Math.max(Math.abs(n.x-value.x),Math.abs(n.y-value.y))<.35*pitch);
            if(next ? next.face===value.face : depthOf(value)>1)continue;
            const frame=this.project(input,value,item);
            if(frame)visible.push({...choice,frame});
        }
        if(!choices.length)return null;
        const direct=visible.length===1 ? visible[0] : null;
        const raw=this.frame.reading?.cards??this.frame.passive;
        const contenders=direct ? null : new Map(choices.map(({card})=>
            [card.value,raw?.[this.frame.index[card.index]]]));
        const {motion,drift,pan}=stackMotion(old,now,pitch,contenders);
        const changing=[...motion.keys()].filter(c=>motion.get(c)!=='still');
        const moving=changing.filter(c=>motion.get(c)!=='drift');
        if(direct){
            if(!moving.length)return steadyStacks(direct,input,drift);
            // A second, genuinely moving stack contradicts a single pick.
            this.awaitingMove=true;
            return null;
        }
        const matches=[], repeats=[], mapped=[];
        let unsettled=false;
        for (const {card:{index,value},item,hand} of choices) {
            const shift=motion.get(value);
            // A pick and a transfer can arrive together. transfer() already
            // checked the exact split and all three reserve faces. Require a
            // unique slide and reject contradictory button evidence.
            const canSlide=agreesWithButtons(item);
            const corrected=shift==='moving' && changing.length===1 && canSlide &&
                correctedSlide(this.frame,index,now,pitch,pan);
            const slide=corrected || shift==='advanced' && moving.length===1 && canSlide &&
                ![...drift].some(([n,p])=>p.face===value.face && depthOf(n)<depthOf(p) &&
                    Math.max(Math.abs(n.x-p.x),Math.abs(n.y-p.y))>=.045*pitch);
            if(input.confirmPick==null && (changing.length>1 ||
               changing.length===1 && changing[0]!==value || shift && !slide)){
                unsettled=true;
                if(!item && shift && (changing.length===0 || changing.length===1 && changing[0]===value)){
                    const frame=this.mappedStack(input,value,shift);
                    if(frame)mapped.push({frame,card:{index,value},item,hand});
                }
                if(!slide)continue;
            }
            const frame=this.project(input,value,item);
            if(!frame){
                // A plausible slide must still fit the confirmed map.
                if(slide)unsettled=true;
                continue;
            }
            const pick={frame,card:{index,value},item,hand,corrected,slide};
            const change=slide ? steadyStacks(pick,input,drift) : pick;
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
        let stamp=observationKey(input);
        if (stamp===this.stamp) {
            this.awaitingMove=false;
            if(this.frame.reading || this.frame.passive)this.frame={...this.frame,reading:null,passive:null};
            return {...this.result,usedItem:null,recovered:0};
        }
        const change=this.transition(input);
        if (!change?.frame) return null;
        if(change.stable){
            // Repeated quiet captures may be filtered upstream. Retain only
            // the most recent verified reading, never accumulate offsets.
            const reading=!change.card && !change.item ? {...input} : null;
            change.frame.reading=reading;
            // Replay the raw pick or transfer so a simultaneous stack
            // offset cannot count again on restart.
            if(!reading)change.frame.passive=input.cards;
            stamp=observationKey({...input,cards:change.stable});
            if(stamp===this.stamp){
                // A duplicate must not append a second, recentered event
                // which would erase the original offset during replay.
                input.cards=this.frame.passive??change.stable;
                this.frame={...this.frame,reading};
                return {...this.result,usedItem:null,recovered:0};
            }
            if(reading)input.cards=change.stable;
        }
        // Persist that observation only if a verified move actually used it.
        if(change.corrected)this.intermediate=[this.frame.reading];
        const {frame,card,item,hand,gap}=change;
        const s=this.session;
        const previous=this.frame?.view;
        // A delayed button can disambiguate a transfer on a quiet frame
        // or together with a verified +1 board pick. Neither tray change
        // can include a second transfer. A triple would be ambiguous.
        const sameTransfer=this.possibleMoveOut && previous && !item && !gap &&
            !input.reviveOverride && same(reserve(previous),reserve(input)) &&
            (card ? !card.value.reserve && input.tray.length===previous.tray.length+1 :
                same(previous.tray,input.tray));
        const correctedTransfer=sameTransfer && input.spent?.length===1 &&
            input.spent[0]==='move_out' && input.items.move_out===false;
        if(correctedTransfer){
            input.items={...input.items,revive:true};
            stamp=observationKey(input);
        }
        this.possibleMoveOut=!!change.possibleMoveOut ||
            !!(sameTransfer && !card && !input.spent?.length && input.items.move_out && !input.items.revive);
        const undo=item==='undo' && !change.undoUnplaced ? s.lastPick.card : null;
        if(item==='move_out' || item==='revive'){
            this.buriedRow=tops(previous).filter(c=>c.reserve);
        }else if(item==='undo' && undo?.reserve){
            this.buriedRow=this.beforeReserve;
        }else if(card?.value.reserve){
            this.beforeReserve=this.buriedRow;
            if(this.buriedRow?.length){
                const seen=tops(frame.view).filter(c=>c.reserve);
                // Keep only the still-covered row. Appearing lower cards
                // cannot authorize a second reappearance later.
                const prior=tops(previous).filter(c=>c.reserve);
                const exposed=seen.filter(c=>!prior.some(t=>t!==card.value &&
                    Math.abs(t.x-c.x)<.08*s.pitch));
                this.buriedRow=this.buriedRow.filter(c=>!exposed.some(t=>Math.abs(t.x-c.x)<.08*s.pitch));
                if(prior.length===1)this.buriedRow=null;
            }
        }
        if (!this.matched && !this.steps && !card && !item && (input.undoFace || input.pendingShuffle)) {
            // A segment may start just after a missed action. Zero cannot be
            // the ID of an observed board tile or a reserve column.
            const previous=input.undoFace ? {id:0,face:input.undoFace} : null;
            s.resume(previous,input.pendingShuffle);
        }
        // Keep two independent pre-pick views for checking an isolated
        // depth reading. Idle scans and failed probes cannot advance them.
        if(!this.matched && (card || item || gap)){
            this.earlierPick=card && !item && !gap && this.beforePick ?
                {view:this.beforePick,picked:this.picked} : null;
            // Mid-round sessions have no learning trace. Remember measured
            // sites even after their stripes disappear. Forks share the old
            // array, so only append by replacing it.
            const known=this.stackSites??[];
            const added=previous.cards.filter((c,i)=>!c.parents.length && !c.reserve && c.blind &&
                (i===card?.index ? card.value.blind : depthOf(c)>1) && !known.some(p=>
                    Math.max(Math.abs(p.x-c.x),Math.abs(p.y-c.y))<.075*s.pitch));
            if(added.length)this.stackSites=known.concat(added.map(({x,y})=>({x,y})));
        }
        if(card || item || gap)this.unplaced=null;
        if(change.faceOnly || change.undoUnplaced){
            // After a verified payout a pick can have a unique observable
            // effect but no unique coordinate. Update only that effect.
            // No previous slot is usable for an undo recommendation.
            if(change.faceOnly){
                this.unplaced=previous;
                if(previous.tray.filter(f=>f===change.faceOnly).length===2){
                    s.cleared+=3;
                    s.totals[change.faceOnly]+=3;
                }
                this.steps++;
            }else this.steps--;
            this.beforePick=this.picked=this.earlierPick=null;
            s.lastUndo=null;
            s.undoFollowup=null;
            s.remaining.previous=null;
            s.remaining.pickedSlot=undefined;
            s.resume(null,false);
        }else if(gap){
            s.commitGroup(gap,item,hand,change.transferAt);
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
        // Uncertain reserve history must not fund a seventh pick. Keep the
        // user's inventory intact until a transfer or the button confirms it.
        if (input.reviveUncertain) {
            s.items.revive=0;
            // A late join may show a disabled button without a recorded use.
            // Exclude it from this decision without spending it in the log.
            for(const key of Object.keys(s.items))
                if(input.dimmedItems?.includes(key)) s.items[key]=0;
        }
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
        // The match describes this transition only. Duplicate captures
        // return the cached recommendation without reporting another pick.
        if(correctedTransfer)return {...this.result,correctedTransfer:true};
        return change.expectedSteps ? {...this.result,expectedSteps:change.expectedSteps} : this.result;
    }
}
