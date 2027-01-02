import {inferUnderlay} from './snapshot_projection.mjs';
import {validPath} from './screen_gold_memory.mjs';
import {missingReserves} from './pick_recovery.mjs';

function ordinaryBoard(player,input) {
    return player.session.mode==='ordinary' &&
        !player.session.world.colors.known.size && !player.history.original?.layout &&
        !player.history.original?.world?.colors?.length &&
        !input.cards.some(c=>c.marked || c.gold || c.face>16);
}

function nextFrame(input, cards, tray, pick) {
    return {cards, tray, items:{...input.items}, rules:input.rules, pitch:input.pitch,
        spent:[], colorFaces:input.colorFaces, undoFace:tray.length<input.tray.length ? null : pick.face,
        pendingShuffle:false};
}

// The planner only receives the current observation and confirmed history.
// Cache one four-cell underlay per previously lifted position, never its face.
const P=512;
const tiles=id=>{const s=Math.floor(id/P);return [s,s+4,s+4*P,s+4*P+4]};
function depths(cs){
 const d=[];
 for(const c of cs)d.push(c.parents.length?1+Math.max(...c.parents.map(p=>d[p])):0);
 return d;
}
function grid(input,round) {
 const surface=new Map(),at=new Map(),keys=[];
 input.cards.forEach((c,i)=>{
    if(c.reserve || c.blind)return;
    const id=round.id(c);
    at.set(id,i);keys[i]=id;
    for(const k of tiles(id))if(!surface.has(k))surface.set(k,id);
 });
 return {surface,at,keys,depth:depths(input.cards)};
}
// Preserve the order among surviving tops when the reader appends marked
// tiles separately. Match its row order on the other layers.
const pos=(a,b)=>a.y-b.y || a.x-b.x;
function project(input,i,g,surface,mark){
 const cells=Array.from(input.cards,(_,n)=>n).filter(n=>i!==n);
 const cs=input.cards;
 const ps=new Map();
 for(const n of cells){
    const c=cs[n];
    if(c.blind||c.reserve||!c.parents.length){ps.set(n,[]);continue;}
    const set=new Set();
    for(const k of tiles(g.keys[n])){
      const p=g.at.get(surface.get(k));
      if(p==null)return {why:'missing'};
      if(p!==n)set.add(p);
    }
    if(!set.size && !mark.has(g.keys[n]))return {why:'marker'};
    const parents=c.parents.filter(p=>set.delete(p));
    ps.set(n,parents.concat([...set]));
 }
 const ordered=[],remap=new Map();
 const add=n=>{remap.set(n,ordered.length);ordered.push(n)};
 const layer=()=>cells.filter(n=>!remap.has(n)&&!cs[n].reserve&&ps.get(n).every(p=>remap.has(p))).sort((a,b)=>pos(cs[a],cs[b]));
 const ready=layer();
 const previous=cells.filter(n=>!cs[n].reserve&&!cs[n].parents.length);
 if(previous.some((n,j)=>j&&pos(cs[previous[j-1]],cs[n])>0)){
    ready.sort((a,b)=>Number(!!(cs[a].marked||mark.get(g.keys[a])))-
        Number(!!(cs[b].marked||mark.get(g.keys[b])))||pos(cs[a],cs[b]));
 }
 ready.forEach(add);
 cells.filter(n=>cs[n].reserve).forEach(add);
 for(let j=0;j<4;j++)layer().forEach(add);
 if(ordered.length!==cells.length)return {why:'depth'};
 const updated=depths(ordered.map(n=>({parents:ps.get(n).map(p=>remap.get(p))})));
 if(ordered.some((n,j)=>g.depth[n]===4&&updated[j]!==4))return {why:'depth'};
 return {cards:ordered.map(n=>{
    const c=cs[n],parents=ps.get(n).map(p=>remap.get(p));
    const card={...c,parents};
    if(!parents.length&&c.parents.length&&mark.get(g.keys[n]))card.marked=true;
    return card;
 })};
}

// The only persisted facts are the occurrence keys below a lifted tile
// and whether each seen top had a rotating frame. No deal-specific faces.
const validKey=k=>Number.isSafeInteger(k)&&k>=0&&k<P**3;
export class RevealBook {
 constructor(data){
    this.cache=new Map();
    this.mark=new Map();
    if(!Array.isArray(data)||data.length>2048)return;
    for(const row of data){
        if(!Array.isArray(row))continue;
        const [id,marked,below]=row;
        if(!validKey(id)||typeof marked!=='boolean')continue;
        this.mark.set(id,marked);
        if(below===false || (Array.isArray(below)&&below.length===4&&
            below.every(k=>k===null||validKey(k))))this.cache.set(id,below);
    }
 }
 snapshot(){
    return Array.from(this.mark,([id,m])=>[id,m,this.cache.get(id)??null]);
 }
 observe(round,view,pick){
    const g=grid(view,round);
    for(const [id,i] of g.at){
        const c=view.cards[i];
        if(!c.parents.length)this.mark.set(id,!!c.marked||this.mark.get(id)===true);
    }
    if(!pick||pick.blind||pick.reserve)return;
    const id=round.picks.at(-1);
    if(!validKey(id))return;
    this.mark.set(id,!!pick.marked||this.mark.get(id)===true);
    const below=tiles(id).map(k=>g.surface.get(k)??null);
    if(below.includes(null)&&g.depth.some(d=>d>=4))return;
    const old=this.cache.get(id);
    // A disagreement disqualifies this site from lookahead on later rounds.
    if(old===false || (old&&old.some((k,i)=>k!==below[i])))this.cache.set(id,false);
    else this.cache.set(id,below);
 }
 predict(player,input,i,count){
   const c=input.cards[i],r=player.round,g=grid(input,r);
   const id=g.keys[i];
   if(count>=5)return {why:'cap'};
   const tray=insert(input.tray,c.face);
   if(tray.length<input.tray.length && (player.history.prior || !ordinaryBoard(player,input)))
       return {why:'triple'};
   if(tray.length>=7)return {why:'full'};
   if(c.blind)return {why:'blind'};
   let cards;
   if(c.reserve){
     const col=player.session.columns.get(Math.round(c.x/input.pitch));
     if(col?.length!==1)return {why:'stack'};
     cards=input.cards.filter((_,n)=>n!==i).map(t=>({...t,parents:t.parents.map(p=>p>i?p-1:p)}));
   }else{
     // A conflicting observation (false) must never be replaced by an inference.
     // A partial map can still use the visible corners of a previously unseen top.
     let below=this.cache.get(id);
     const inferred=below===undefined && ordinaryBoard(player,input);
     if(inferred){
         const underlay=inferUnderlay(input,i);
         if(!underlay)return {why:'unseen'};
         below=underlay.cover.map(j=>j===null ? null : g.keys[j]);
         if(below.includes(undefined))return {why:'missing'};
         // A covered cell could also reveal a timer or a rotating face.
         // Agreement across the ordinary symbols cannot verify that frame.
         if(underlay.choices)return {why:'unknown-layer'};
     }
     if(!below)return {why:'unseen'};
     const unseen=below.some(k=>k!=null&&!g.at.has(k));
     // A rotating tile may be absent from a dim corner. An empty cell in
     // the last deal, or a guessed face, cannot verify its next appearance.
     // Finish this batch at the pick and read the newly exposed frame.
     if(player.session.mode==='color' && (below.includes(null) || unseen))
         return {why:'color-reveal'};
     if(unseen)return {why:'unknown-face'};
     const surface=new Map(g.surface);
     tiles(id).forEach((k,t)=>surface.set(k,below[t]));
     let mark=this.mark;
     if(inferred){
       mark=new Map(mark);
       for(const k of below)if(k!=null&&!mark.has(k))mark.set(k,false);
     }
     const result=project(input,i,g,surface,mark);
     if(!result.cards)return result;
     cards=result.cards;
   }
   return {next:nextFrame(input,cards,tray,c)};
 }
}
// Branch from a partial, non-gold memory after a pending pick.
// All trial state is isolated. A probe can never update the saved map.
const copy=(obj,fields={})=>Object.assign(Object.create(Object.getPrototypeOf(obj)),obj,fields);
const forkGraph=x=>!x?x:copy(x,{removed:x.removed.slice(),mass:x.mass.slice(),height:x.height.slice(),reveals:x.reveals.slice()});
function fork(base){
 const s=base.session,w=s.world,t=base.round;
 if(s.complete||s.activeGold)throw Error('unsupported');
 const round=copy(t,{counts:new Map(t.counts),picks:t.picks.slice(),graph:forkGraph(t.graph)});
 const history=copy(base.history,{round,trace:base.history.trace.slice(),
   corners:new Map([...base.history.corners].map(([k,v])=>[k,new Set(v)])),
   book:new RevealBook(base.history.book.snapshot()),draft:null,
   save(data){this.draft=data;}
 });
 const side=w.sides&&copy(w.sides,{rows:w.sides.rows.map(p=>({...p,book:{...p.book,samples:p.book.samples.slice()},measured:new Set(p.measured)}))});
 if(side)side.last=side.rows[w.sides.rows.indexOf(w.sides.last)]??null;
 const world=copy(w,{history,round,sides:side,original:t.graph===w.original?round.graph:forkGraph(w.original),
   progress:{...w.progress},limits:new Map(w.limits),colors:copy(w.colors,structuredClone(w.colors))});
 const m=s.base.memory;
 const session=copy(s,{round,world,items:{...s.items},base:copy(s.base,{memory:copy(m,{slots:new Map(m.slots),lastBoardPick:new Map(m.lastBoardPick),live:m.live.slice()})}),
   faces:new Map(s.faces),confirmed:new Set(s.confirmed),columns:new Map([...s.columns].map(([k,v])=>[k,v.slice()])),totals:s.totals.slice()});
 session.resume(s.lastPick,false);
 return copy(base,{session,history,round,offer:null,intermediate:null,simulating:true});
}
function insert(tray,face){
    if(tray.filter(f=>f===face).length===2)return tray.filter(f=>f!==face);
    const hand=tray.slice(), i=hand.indexOf(face);
    hand.splice(i<0?hand.length:i+1,0,face);
    return hand;
}
const same=(a,b)=>a.length===b.length && a.every((x,i)=>x===b[i]);

// Two exposed matches can finish a triple and restore the preceding
// tray. If the new tops could also reproduce the old screen, the next
// capture might look like an undo. Ask for an intermediate view instead.
function couldLookLikeUndo(game,removed,hand){
    const before=game.beforePick;
    if(!before || !game.session.lastPick || !same(hand,before.tray))return false;
    const {slots,taken,pitch}=game.round;
    const live=i=>!taken.has(i) && !removed.includes(i);
    const tops=slots.filter((s,i)=>live(i) && !s[3].some(live));
    const prior=before.cards.filter(c=>!c.reserve && !c.parents.length);
    return tops.length===prior.length && prior.every(c=>tops.some(([x,y])=>
        Math.max(Math.abs(x-c.x),Math.abs(y-c.y))<.14*pitch));
}

// Only offer targets already visible in the original image. A saved
// prefix can guide matching, but cannot prove that a tile was picked.
export function visiblePicks(game,result){
    const s=game.session,frame=game.frame;
    if(!game.matched || !s.mappedOrdinary || !s.prefix?.length || !frame ||
       result.scoreMode!=='beam' || result.index==null || result.item || result.risk ||
       result.outOfSync || result.awaitingMove || result.issue || game.paid ||
       s.world?.colors.known.size || game.history?.pendingReveal!=null ||
       s.observation.v.active<=18 || s.lastUndo!=null)return null;
    const {cards,tray}=frame.view;
    if(cards.some(c=>c.marked || c.gold!=null || c.face<1 || c.face>16 || c.stack?.bolts?.length) ||
       tray.includes(17))return null;
    // Leave the three stationary board tiles required for gap verification.
    const limit=Math.min(6,cards.filter(c=>!c.reserve && !c.parents.length).length-3);
    const picks=[],removed=[];
    const recheck=s.observation.v.active<=165;
    let hand=tray,keep=0;
    for(const i of s.prefix){
        if(picks.length>=limit)break;
        const j=s.observation.index[i],c=cards[j],source=frame.index[j];
        if(!c || c.blind || c.reserve || c.parents.length || !Number.isInteger(source) ||
           picks.includes(source) || (!picks.length && source!==result.index))break;
        const next=insert(hand,c.face);
        const clear=next.length<hand.length;
        if(next.length>=7)break;
        // At four occupied slots, only continue a late group if the next
        // visible pick clears immediately. Never override the first choice.
        if(recheck && picks.length && hand.length>=4 && !clear)break;
        removed.push(c.slot);
        if(removed.length>=2 && couldLookLikeUndo(game,removed,next))break;
        picks.push(source);
        if(clear || next.length<=4)keep=picks.length;
        // Keep longer groups in the opening. Later, look at the actual
        // board after a triple before choosing how to use the free slots.
        if(recheck && clear)break;
        hand=next;
    }
    return keep>=2?picks.slice(0,keep):null;
}
// Reconcile a set of previously visible picks, independently of the offered
// route. The two screenshots identify the removed sites, not their order.
// A legal tray ordering is a witness only. Do not synthesize skipped views.
function trayWitness(from,to,removed,reserve=null) {
    if(from.length>=7 || to.length>=7)return null;
    const net=Array(17).fill(0);
    for(const f of from)net[f]++;
    for(const c of removed)net[c.card.face]++;
    for(const f of to)net[f]--;
    if(reserve)for(const f of reserve)net[f]--;
    if(net.some(n=>n<0||n%3))return null;
    const seen=new Set(),path=[];
    let budget=4096;
    function visit(mask,tray) {
        if(!mask)return reserve ? tray.length===7 && same(tray.slice(3),to) &&
            same(tray.slice(0,3).sort(),reserve) : same(tray,to);
        const key=mask+':'+tray.join(',');
        if(seen.has(key)||--budget<0)return false;
        seen.add(key);
        let tried=0;
        for(let i=0;i<removed.length;i++){
            if(!(mask&(1<<i)))continue;
            const step=removed[i], face=step.card.face;
            if(tried&(1<<face))continue;
            tried|=1<<face;
            const next=insert(tray,face);
            if(next.length>=7 && !(reserve && mask===(1<<i)))continue;
            path.push({...step,tray});
            if(visit(mask^(1<<i),next))return true;
            path.pop();
            if(budget<0)break;
        }
        return false;
    }
    return visit((1<<removed.length)-1,from) ? path : null;
}

// Require the old path minus its first segment, translated to the new
// centre. A lost stripe or a shift of the whole capture is insufficient.
function measuredStep(c,t,pitch) {
    const a=c.stack?.path, b=t.stack?.path;
    if(!t.blind || t.reserve || !validPath(a) || !validPath(b) ||
       c.stack.remaining!==a.length || t.stack.remaining!==b.length ||
       a.length!==b.length+1)return false;
    const [dx,dy]=a[1];
    return Math.abs((t.x-c.x)/pitch-dx/8)<.035 &&
        Math.abs((t.y-c.y)/pitch-dy/8)<.035 &&
        b.every(([x,y],i)=>x+dx===a[i+1][0] && y+dy===a[i+1][1]);
}

// On a bent stack the visible stripes can be traced from the other end.
// Require the whole prefix to survive, with one segment lost at the bend's
// far end and an independent one-eighth-tile displacement on that axis.
function shortenedTurn(c,t,pitch,anchors){
    const a=c.stack?.path, b=t.stack?.path;
    if(!validPath(a) || !validPath(b) || c.stack.remaining!==a.length ||
       t.stack.remaining!==b.length || a.length!==b.length+1 ||
       !b.every((p,i)=>same(p,a[i])))return false;
    const [u,v]=a[1], dx=a.at(-1)[0]-a.at(-2)[0], dy=a.at(-1)[1]-a.at(-2)[1];
    const step=([x,y])=>Math.abs((t.x-c.x-x)/pitch-dx/8)<.035 &&
        Math.abs((t.y-c.y-y)/pitch-dy/8)<.035;
    if(u*dx+v*dy!==0 || !step([0,0]) || !anchors.every(step))return false;
    let turned=false;
    for(let i=1;i<a.length;i++){
        const x=a[i][0]-a[i-1][0], y=a[i][1]-a[i-1][1];
        if(x===dx && y===dy)turned=true;
        else if(turned || x!==u || y!==v)return false;
    }
    return true;
}

export function recoverStackTurn(game,input){
    const old=game.frame?.view, s=game.session;
    if(!old || game.matched || !game.awaitingMove || game.simulating || game.paid ||
       game.pendingRepeat || game.history?.pendingReveal!=null || s.activeGold ||
       game.frame.reading || game.frame.passive || input.confirmPick!=null ||
       input.victory || input.spent?.length || input.pendingShuffle || input.inferredRevival ||
       old.tray.length>=7 || input.tray.length>=7 || old.tray.includes(17) ||
       Math.abs(input.pitch-s.pitch)>s.pitch*.02)return null;
    // Late joins mask revival (and dimmed buttons) for scoring. Compare
    // the actual readings; an unchanged mask is not a spent item.
    if(!!old.reviveUncertain!==!!input.reviveUncertain ||
       !same(old.dimmedItems??[],input.dimmedItems??[]) ||
       Object.keys(s.items).some(k=>!!old.items[k]!==!!input.items[k] ||
          (!old.reviveUncertain && !!s.items[k]!==!!input.items[k])))return null;
    const top=c=>!c.parents.length;
    const left=new Set(input.cards.filter(top));
    const anchors=[];
    let card=null, replacement=null;
    for(const [index,c] of old.cards.entries()){
        if(!top(c))continue;
        const distance=t=>Math.max(Math.abs(c.x-t.x),Math.abs(c.y-t.y))/s.pitch;
        const peers=[...left].filter(t=>distance(t)<.20);
        if(peers.length!==1)return null;
        const [t]=peers;
        left.delete(t);
        if(!!c.reserve!==!!t.reserve || !!c.blind!==!!t.blind || !!c.marked!==!!t.marked ||
           [c,t].some(p=>!p.face || p.face>16 || p.gold!=null || p.stack?.bolts?.length))return null;
        if(distance(t)<.035){
            // project() also requires legal recolouring after a triple.
            if(c.face!==t.face && (!c.marked || c.reserve || c.blind))return null;
            if(c.stack?.remaining!==t.stack?.remaining || c.rim?.count!==t.rim?.count)return null;
            if(!c.blind && !c.reserve && !c.marked)anchors.push([t.x-c.x,t.y-c.y]);
            continue;
        }
        if(card || !c.blind || c.reserve || c.marked || c.face!==t.face ||
           !same(insert(old.tray,c.face),input.tray))return null;
        card={index,value:c};
        replacement=t;
    }
    if(!card || anchors.length<3 || left.size ||
       !shortenedTurn(card.value,replacement,s.pitch,anchors))return null;
    const frame=game.project(input,card.value);
    if(!frame || (game.history?.original &&
       game.history.missingReveals(frame.view,card.value).length))return null;
    return {frame,card,hand:input.tray,slide:true};
}

// A transfer can settle while an ad hides the board. Require independent
// button evidence, and only accept one ordering of the visible removals.
// Never manufacture a screenshot for the missing intermediate hand.
function transferPath(from,to,removed,reserve,item){
    const before=item==='revive' ? 7-from.length : 0;
    if(before<0 || before>1 || removed.length<=before ||
       removed.length>2 || (before && removed.length!==2))return null;
    const orders=removed.length===1 ? [removed] : [removed,removed.slice().reverse()];
    let match=null;
    for(const order of orders){
        const hand=before ? insert(from,order[0].card.face) : from;
        if(hand.length<3 || (item==='revive' ? hand.length!==7 : hand.length>=7) ||
           !same(hand.slice(0,3).sort(),reserve))continue;
        let tray=hand.slice(3);
        const gap=before ? [{...order[0],tray:from}] : [];
        for(const step of order.slice(before)){
            gap.push({...step,tray});
            tray=insert(tray,step.card.face);
        }
        if(!same(tray,to))continue;
        if(match)return null;
        match={gap,item,hand,transferAt:before};
    }
    return match;
}

// Two visible, ordinary copies can complete a triple between captures.
// The first pick cannot redraw the board. The second can change rotating
// faces, so validate survivors by template slot, not by face alone.
export function recoverColorPair(game,input){
    const old=game.frame?.view, s=game.session, round=game.round;
    if(!old || !game.matched || !s.mappedColor || game.simulating || game.paid ||
       game.pendingRepeat || game.history?.pendingReveal!=null || input.confirmPick!=null ||
       input.victory || input.pendingShuffle || input.spent?.length ||
       input.reviveUncertain || input.inferredRevival || Math.abs(input.pitch-s.pitch)>4 ||
       old.tray.length>5 || old.tray.length!==input.tray.length+1 ||
       Object.keys(s.items).some(k=>!!s.items[k]!==!!input.items[k]))return null;
    const face=old.tray.find(f=>!input.tray.includes(f));
    if(!face || old.tray.filter(f=>f===face).length!==1 ||
       !same(old.tray.filter(f=>f!==face),input.tray))return null;
    const special=c=>c.gold!=null || c.stack?.bolts?.length || c.face>16;
    if(old.tray.includes(17) || old.cards.some(special) || input.cards.some(special))return null;

    const {colors}=s.world, {v,index}=s.observation;
    const near=(a,b)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<
        (a.blind ? .035 : .06)*s.pitch;
    const now=input.cards.filter(c=>!c.parents.length && !c.reserve);
    const removed=[];
    for(const [i,c] of old.cards.entries()){
        if(c.parents.length || c.reserve || now.some(t=>near(c,t)))continue;
        if(c.blind || c.marked || colors.known.has(c.slot) || c.face!==face)return null;
        const observed=v.cards[index.indexOf(i)];
        if(!observed?.ready || observed.face!==face)return null;
        removed.push({card:c,id:observed.id});
    }
    if(removed.length!==2)return null;
    const gap=trayWitness(old.tray,input.tray,removed);
    if(!gap)return null;
    const taken=new Set(round.taken);
    for(const {card} of gap)taken.add(card.slot);
    const frame=round.project({...input,pitch:s.pitch},taken);
    if(!frame)return null;

    // Projection checks the entire new surface. Reserve columns are not
    // template slots, so independently require a one-to-one unchanged row.
    const left=new Set(frame.view.cards.filter(c=>!c.parents.length));
    let anchors=0,redrawn=false;
    for(const c of old.cards){
        if(c.parents.length || removed.some(r=>r.card===c))continue;
        const peers=[...left].filter(t=>!!t.reserve===!!c.reserve && near(c,t) &&
            (c.reserve || c.slot===t.slot));
        if(peers.length!==1)return null;
        const [t]=peers;
        left.delete(t);
        if(!c.face || !t.face || !!c.marked!==!!t.marked ||
           c.stack?.remaining!==t.stack?.remaining || c.rim?.count!==t.rim?.count)return null;
        if(c.face!==t.face){
            if(c.reserve || c.blind || !c.marked || !colors.known.has(c.slot) ||
               colors.fixed.has(c.slot))return null;
            redrawn=true;
        }else if(!c.reserve && !c.blind && !c.marked && !colors.known.has(c.slot))anchors++;
    }
    if(anchors<3 || (!redrawn && !left.size))return null;
    for(const c of left){
        if(c.reserve || c.blind || !c.face || (c.marked && !colors.known.has(c.slot)))return null;
        const [x,y,,parents]=round.slots[c.slot];
        if(!near(c,{x,y}) || !removed.some(r=>parents.includes(r.card.slot)))return null;
    }
    return {gap,frame};
}

export function checkGap(game,input,extended=false,problem=null,expected=null) {
    const old=game.frame?.view, s=game.session, h=game.history;
    // On a rotating layout allow only two ordinary copies that finish
    // one triple, with one independently measured, mapped stack slide.
    // No redraw or intermediate choice of a rotating face is inferred.
    const paired=extended && game.matched && s.mappedColor && old &&
        old.tray.length<=5 && old.tray.length===input.tray.length+1 &&
        !input.spent?.length && !input.reviveUncertain && !input.inferredRevival &&
        !old.cards.some(c=>c.reserve) && !input.cards.some(c=>c.reserve);
    // A failed probe must never modify the input (it may be checkpointed).
    // Report only the rejected rule and normalized tile position.
    const reject=(check,c)=>{
        if(problem)problem.failure={check,...(c && !c.reserve ? {site:[c.x,c.y]} : {})};
        return null;
    };
    if(!old || game.simulating || input.confirmPick!=null || input.pendingShuffle ||
       input.victory || game.paid || h?.pendingReveal!=null ||
       s.activeGold || (!paired && (s.mode!=='ordinary' || s.world?.colors.known.size)))return null;
    if(Math.abs(s.pitch-input.pitch)>4)return reject('scale');
    const emptyReserve=extended && !input.reviveUncertain && !input.reviveOverride &&
        !old.cards.some(c=>c.reserve);
    const lit=emptyReserve && input.moveStillLit && s.items.revive && s.items.move_out && input.items.move_out;
    const revive=lit && input.tray.length===4 && old.tray.length<=5;
    const afterRevive=lit && old.tray.length>=6 && [2,5].includes(input.tray.length);
    const afterMove=emptyReserve && s.items.move_out && input.items.move_out===false &&
        input.spent?.includes('move_out') && old.tray.length>=3 && old.tray.length<7;
    const transfer=afterRevive ? 'revive' : afterMove ? 'move_out' : null;
    if(input.spent?.length && (input.spent.length!==1 ||
       input.spent[0]!== (revive ? 'revive' : transfer)))return reject('tool');
    if(extended && !paired && (input.colorFaces?.length || s.detected || input.returned && !input.tray.length))return null;
    const special=c=>c.marked || c.gold!=null || c.face<1 || c.face>16 || c.stack?.bolts?.length;
    if(old.cards.some(special)||input.cards.some(special)||
       old.tray.includes(17)||input.tray.includes(17))return null;
    const dist=(a,b)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))/s.pitch;
    const remaining=new Set(input.cards.filter(c=>!c.parents.length));
    // Do not pre-empt the runner's empty-tray redeal checks.
    if(extended && !input.tray.length &&
       remaining.size>old.cards.filter(c=>!c.parents.length && !c.reserve).length+2)return null;
    let reserve=null;
    if(revive || transfer){
        const row=[...remaining].filter(c=>c.reserve).sort((a,b)=>a.x-b.x);
        if(row.length!==3 || row.some((c,i)=>c.blind || Math.abs(c.y-row[0].y)>.06*s.pitch ||
           i && Math.abs((c.x-row[i-1].x)/s.pitch-1)>.35) ||
           new Set(row.map(c=>Math.round(c.x/s.pitch))).size!==3)return null;
        reserve=row.map(c=>c.face).sort();
        for(const c of row)remaining.delete(c);
    }
    const mapped=game.matched && (s.mappedOrdinary || paired);
    const rowPicks=extended && !paired && !reserve ? missingReserves(game,input) : null;
    const removed=[], recheck=new Map(), slides=new Map();
    const {v,index}=s.observation;
    let anchors=0, extraProof=!!reserve || !!rowPicks;
    for(const [i,c] of old.cards.entries()){
        if(c.parents.length)continue;
        const near=[...remaining].filter(t=>!!t.reserve===!!c.reserve && dist(t,c)<(c.blind ? .075 : .10));
        if(near.length>1)return reject('overlap',c);
        if(near.length){
            const [t]=near;
            // The old top has already been projected. Even a measured rim
            // or path on the raw scan can belong to a covered neighbour.
            // Require the same mapped slot after verifying the whole move.
            if(!!c.blind!==!!t.blind){
                if(!mapped || c.reserve || t.face!==c.face || dist(t,c)>.035)
                    return reject('stackFlag',t);
                recheck.set(t,c.slot);
            }
            remaining.delete(t);
            if(t.face===c.face){
                if(extended && c.blind && (dist(t,c)>.035 ||
                   c.stack?.remaining!==t.stack?.remaining || c.rim?.count!==t.rim?.count))return null;
                if(!t.reserve && (!extended || !c.blind && dist(t,c)<.04))anchors++;
                continue;
            }
            if(!extended || c.blind || c.reserve || dist(t,c)>=.04)return reject('changed',c);
            extraProof=true;
        }
        const observed=v.cards[index.indexOf(i)];
        if(c.reserve && !rowPicks?.has(c))return null;
        if(!observed?.ready || observed.face!==c.face)return null;
        removed.push({card:c,id:observed.id});
    }
    if(anchors<3)return reject('anchors');
    if(removed.length<(transfer ? 1 : 2) || removed.length>15)return reject('count');
    if(paired && (removed.length!==2 || removed[0].card.face!==removed[1].card.face ||
       removed.filter(r=>r.card.blind).length!==1 ||
       removed.some(r=>s.world.colors.known.has(r.card.slot))))return null;
    for(const {card:c} of removed){
        if(removed.some(t=>t.card!==c && dist(c,t.card)<.85))return reject('overlap',c);
        if(!c.blind)continue;
        if(extended && mapped && c.mappedStep){
            const [dx,dy]=c.mappedStep;
            const next=[...remaining].filter(t=>t.blind && !t.reserve &&
                Math.abs((t.x-c.x)/s.pitch-dx/8)<.035 &&
                Math.abs((t.y-c.y)/s.pitch-dy/8)<.035);
            if(next.length!==1)return reject('slide',c);
            slides.set(next[0],c.slot);
            remaining.delete(next[0]);
            extraProof=true;
            continue;
        }
        if(paired)return null;
        if(extended && c.stack){
            const next=[...remaining].filter(t=>measuredStep(c,t,s.pitch));
            if(next.length!==1)return reject('slide',c);
            slides.set(next[0],c.slot);
            remaining.delete(next[0]);
            extraProof=true;
            continue;
        }
        // Only one measured shift and exactly one less edge is admissible.
        const dx=c.rim?.dx;
        if(!dx || !(c.rim.count>=2))return reject('slide',c);
        const shifted=[...remaining].filter(t=>t.blind && t.rim?.dx===dx &&
            t.rim.count===c.rim.count-1 && Math.abs(t.y-c.y)<s.pitch*.06 &&
            Math.abs((t.x-c.x)/s.pitch-dx/8)<.04);
        if(shifted.length!==1)return reject('slide',c);
        slides.set(shifted[0],c.slot);
        remaining.delete(shifted[0]);
    }
    if(paired && remaining.size)return null;
    for(const t of remaining){
        if(t.blind && !mapped)return reject('stackNew',t);
        if(t.reserve || !removed.some(({card:c})=>{
            if(c.blind || c.reserve)return false;
            const dx=Math.abs(c.x-t.x)/s.pitch,dy=Math.abs(c.y-t.y)/s.pitch;
            return Math.abs(Math.max(dx,dy)-.5)<.13 &&
                (Math.min(dx,dy)<.13 || Math.abs(Math.min(dx,dy)-.5)<.13);
        }))return reject(t.reserve?'tool':'exposure',t);
    }
    // The fallback must add new evidence. Never retry a rejected ordinary
    // gap with looser tray, anchor or map constraints.
    if(extended && (!extraProof || revive && removed.length!==7-old.tray.length))return null;
    const split=transfer && transferPath(old.tray,input.tray,removed,reserve,transfer);
    // A predicted prefix already supplies a legal tray path. Its exact
    // set of disappearances must be independently visible. No intermediate
    // image is manufactured and the group still has no inferred undo target.
    let gap;
    if(expected){
        if(extended || removed.length!==expected.path.length ||
           !expected.path.every(p=>removed.some(r=>r.card===p.card && r.id===p.id)))return null;
        gap=expected.path;
    }else gap=transfer ? split?.gap : trayWitness(old.tray,input.tray,removed,reserve);
    if(!gap)return reject(transfer || reserve ? 'tool' : 'trayOrder');
    // An intervening ambiguous pick is still evidence of tray order.
    // Don't turn a contradictory pair of observations into a new history.
    if(extended && game.pendingRepeat &&
       (transfer || !game.pendingRepeat.candidates.includes(gap[0].card) ||
        !same(game.pendingRepeat.tray,gap[1].tray)))return null;
    let frame;
    if(game.matched){
        const taken=new Set(game.round.taken);
        for(const {card} of gap)if(!card.reserve)taken.add(card.slot);
        frame=game.round.project({...input,pitch:s.pitch},taken,expected?.surface);
        if(!frame)return reject('layout');
        // Projection is authoritative in both directions. A real stack
        // cannot pass as an ordinary exposure even if its stripes vanished.
        // A measured slide must land on the next layer of that same stack.
        for(const [i,c] of frame.view.cards.entries()){
            const tile=input.cards[frame.index[i]];
            if(c.reserve || c.parents.length)continue;
            const [x,y,,parents]=game.round.slots[c.slot];
            const offset=Math.max(Math.abs(tile.x-x),Math.abs(tile.y-y))/s.pitch;
            if(slides.has(tile)){
                if(!c.blind || !parents.includes(slides.get(tile)) || offset>.05)
                    return reject('slide',tile);
            }else if(remaining.has(tile)){
                if(c.blind || !removed.some(r=>parents.includes(r.card.slot)))
                    return reject('stackSite',tile);
            }else if(recheck.has(tile) && c.slot!==recheck.get(tile)){
                return reject('stackSite',tile);
            }
            if(!!tile.blind!==c.blind && offset>.05)
                return reject('stackSite',tile);
        }
    }else{
        frame={view:input,index:input.cards.map((_,i)=>i)};
        // Verify the learned exposures without touching the live map.
        if(game.round.site){
            const r=game.round;
            const test=copy(r,{counts:new Map(r.counts),picks:r.picks.slice(),graph:null});
            for(const {card} of gap)test.confirm(card);
            if(h?.original && copy(h,{round:test}).missingReveals(input).length)return null;
        }
    }
    if(split){
        // Six tiles, a transfer and two missing picks can also mean a
        // move-out before both picks. Keep that alternative only when it
        // explains the same measured removals, reserve and ordered tray.
        const alternate=afterRevive && old.tray.length===6 &&
            transferPath(old.tray,input.tray,removed,reserve,'move_out');
        const possibleMoveOut=!!alternate &&
            alternate.gap.every((p,i)=>p.card===split.gap[i].card);
        return {...split,frame,possibleMoveOut};
    }
    if(revive){
        const last=gap.at(-1);
        return {gap,frame,item:'revive',hand:insert(last.tray,last.card.face)};
    }
    return {gap,frame};
}
const sameCard=(a,b)=>a.x===b.x&&a.y===b.y&&a.face===b.face&&!!a.reserve===!!b.reserve;
const verifiedHistory=game=>game.history?.book && game.history.file && !game.history.issue &&
    game.history.pendingReveal==null && !game.session.complete && game.round.site;
const eligible=game=>verifiedHistory(game) && !game.session.activeGold;

// Returns indices on the original screenshot only. A future top is never
// labelled until it is actually clickable. No lookahead changes live state.
export function plan(game,input,result){
    if(!input.batch || !eligible(game) || result.index==null || result.outOfSync ||
       !result.learning || result.item || result.risk || input.cards.some(c=>!c.face))return null;
    const steps=[],start=input.cards;
    let trial=game, shot=input, index=result.index;
    while(steps.length<5 && index!=null){
        const c=shot.cards[index];
        // An identical tile can replace the top of a blind stack in place.
        // A single pick can ask for confirmation, a skipped frame cannot.
        if(c.blind)break;
        const original=start.findIndex(k=>!k.parents.length&&sameCard(c,k));
        if(original<0 || steps.some(s=>s.index===original))break;
        const tray=insert(shot.tray,c.face);
        // A win can replace the board immediately. Keep a confirmed
        // checkpoint before clearing the last visible tile.
        if(steps.length && !tray.length && shot.cards.length===1)break;
        // Leave the decision about a seventh tile and revival to the user.
        if(tray.length>=7)break;
        steps.push({index:original,before:shot,choice:index,tray});
        if(steps.length>=5)break;
        const p=trial.history.book.predict(trial,shot,index,steps.length);
        if(!p.next)break;
        shot=p.next;
        if(trial===game)trial=fork(game);
        const advice=trial.advise(shot);
        if(!advice || !eligible(trial) || advice.risk || advice.usedItem ||
           !sameCard(c,trial.picked??{}))break;
        index=advice.index;
    }
    return steps.length>=2 ? steps : null;
}

// A predicted intermediate view may omit a newly exposed top. Restore it
// only if the final still actually contains it and the preceding pick was
// the last overlapping blocker. Do not invent hidden faces or timer states.
function addLateTop(before, input, previous, last) {
    const pitch=input.pitch;
    if(previous.blind || previous.reserve || previous.marked)return;
    const overlaps=(a,b)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<.85*pitch;
    const candidates=input.cards.filter(c=>{
        if(c.parents.length || c.reserve || c.blind || c.marked || !(c.face>=1 && c.face<=16))return false;
        const dx=Math.abs(c.x-previous.x)/pitch, dy=Math.abs(c.y-previous.y)/pitch;
        if(Math.max(dx,dy)<.37 || Math.max(dx,dy)>.63 ||
           [dx,dy].some(d=>d>.12 && d<.38))return false;
        if(overlaps(c,last))return false;
        return !before.cards.some(t=>!t.reserve && overlaps(c,t));
    });
    if(candidates.length!==1)return;
    const at=before.cards.findIndex(c=>c.parents.length);
    const index=at<0 ? before.cards.length : at;
    for(const c of before.cards)
        c.parents=c.parents.map(p=>p>=index?p+1:p);
    before.cards.splice(index,0,structuredClone(candidates[0]));
    return candidates[0];
}

// Match any completed prefix in a disposable session. The intermediate
// observations and the final still must ALL pass the normal single-step
// checks before a single map write can be made.
function match(game,input,steps,reconcile=false){
    const trial=fork(game),events=[];
    const last=steps.at(-1),target=last.before.cards[last.choice];
    // Only the skipped frames must reproduce the historical choices.
    trial.session.legacyBatch=true;
    for(let j=1;j<steps.length;j++){
        const step=steps[j];
        const before=structuredClone(step.before);
        if(reconcile && j===steps.length-1){
            // Only fill the last skipped frame. Earlier reveals may have
            // changed other observations and cannot be reconstructed here.
            const prior=steps[j-1];
            if(!addLateTop(before,input,prior.before.cards[prior.choice],target))return;
        }
        const r=trial.advise(before);
        if(!r || !eligible(trial) || r.index!==step.choice ||
           !sameCard(trial.picked??{},steps[j-1].before.cards[steps[j-1].choice]))return;
        events.push(before);
    }
    trial.session.legacyBatch=false;
    const result=trial.advise(input);
    // The final, real frame may be the first one to show a lightning
    // tile or its counter. Finish checking the old offer, then switch to
    // single picks. Never start or extend a batch in gold mode.
    if(!result || !verifiedHistory(trial) || !result.learning || result.issue ||
        result.usedItem || !sameCard(trial.picked??{},target) ||
        trial.steps!==game.steps+steps.length)return;
    return {trial,events,result};
}

export function checkBatch(game,input){
    if(!game.offer || !eligible(game) || input.victory || input.confirmPick!=null ||
       input.spent?.length || Math.abs(input.pitch-game.session.pitch)>4)return null;
    const choices=[];
    for(let n=2;n<=game.offer.length;n++){
        if(!same(game.offer[n-1].tray,input.tray))continue;
        const steps=game.offer.slice(0,n);
        const candidate=match(game,input,steps) ?? match(game,input,steps,true);
        if(candidate)choices.push(candidate);
    }
    return choices.length===1?choices[0]:null;
}

export function commitBatch(game,checked){
    const {trial,events,result}=checked;
    const h=trial.history;
    // Write only the final verified state. If writing fails the caller
    // retains the old session and can retry the very same screenshot.
    delete h.save;
    if(Object.hasOwn(game.history,'save'))h.save=game.history.save;
    // A batch of reserve-only picks changes the tray but not the map.
    if(h.draft)h.save(h.draft);
    delete h.draft;
    Object.assign(game,trial,{intermediate:events,simulating:false});
    return {...result,accepted:events.length+1,
        beforeLast:{cards:events.at(-1).cards,tray:events.at(-1).tray}};
}
