import {insert} from './screen_hint_session.mjs';

// Only examine unsuccessful observations. Coordinates and face IDs are
// already aligned to the last verified session, including reserve columns.
const tops=view=>view.cards.filter(c=>!c.parents.length);
const near=(a,b,pitch)=>!!a.reserve===!!b.reserve &&
    Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<pitch;
const point=c=>[c.x,c.y,c.face,c.reserve?'reserve':c.blind?'stack':'board'];
const same=(a,b)=>a.length===b.length && a.every((f,i)=>b[i]===f);
const ordinary=c=>!c.marked && c.gold==null && !c.stack?.bolts?.length && c.face>=1 && c.face<=16;

// A pickup from a previously transferred row is not a new transfer.
// Exactly one spent transfer rules out another card under a missing top.
// A surviving face must still occupy its own column, even for twins.
export function missingReserves(game,input){
    const s=game.session, old=game.frame?.view;
    if(!old || game.pendingRepeat || game.buriedRow?.length ||
       input.spent?.length || input.reviveUncertain || (input.inferredRevival && s.items.revive) ||
       input.reviveOverride || input.pendingShuffle || input.repeatTray ||
       !!s.items.revive===!!s.items.move_out ||
       Object.keys(s.items).some(k=>!!input.items[k]!==!!s.items[k]))return null;
    const row=tops(old).filter(c=>c.reserve), now=tops(input).filter(c=>c.reserve);
    if(row.length>3 || row.length<=now.length || row.length!==s.columns.size)return null;
    const missing=new Set(row);
    for(const c of row){
        const column=s.columns.get(Math.round(c.x/s.pitch));
        if(c.blind || !ordinary(c) || column?.length!==1 || column[0]?.face!==c.face)return null;
    }
    for(const t of now){
        const peers=row.filter(c=>near(c,t,.08*s.pitch) &&
            Math.round(c.x/s.pitch)===Math.round(t.x/s.pitch));
        if(peers.length!==1 || !missing.delete(peers[0]) || t.blind ||
           !ordinary(t) || peers[0].face!==t.face)return null;
    }
    return missing;
}

// Walk the template in covering order, stopping at the first compatible
// layer per visible site. Require a skipped, previously covered slot.
// Never commit this tentative assignment or infer a count from it.
function skippedLayers(game,now){
    const {round,session:s}=game;
    const before=new Map(tops(game.frame.view).filter(c=>!c.reserve).map(c=>[c.slot,c]));
    const taken=new Set(round.taken), left=new Set(now);
    let skipped=false;
    for(const [i,[x,y,,above]] of round.slots.entries()){
        if(taken.has(i) || above.some(p=>!taken.has(p)))continue;
        const prior=before.get(i);
        const matches=now.filter(c=>Math.max(Math.abs(x-c.x),Math.abs(y-c.y))<.055*s.pitch);
        if(matches.length>1)return false;
        const [t]=matches;
        if(!t || prior && prior.face!==t.face){
            taken.add(i);
            if(!prior)skipped=true;
        }else if(!left.delete(t))return false;
    }
    return skipped && !left.size;
}

// A long interruption can span unseen layers. A surviving reserve row,
// stationary anchors and a playable triple support *local* advice only.
// They do not establish a tray path or authorize a checkpoint update.
export function canResumeVisible(game,input){
    const old=ordinaryRetry(game,input,true), s=game.session;
    if(!old || game.awaitingMove || game.interrupted || !old.tray.length || !input.tray.length ||
       !old.tray.includes(input.tray[0]) || same(old.tray,input.tray) ||
       input.tray.some((f,i)=>i-input.tray.indexOf(f)>1) ||
       !input.cards.some(c=>c.reserve) || !missingReserves(game,input))return false;
    const before=tops(old).filter(c=>!c.reserve), after=tops(input);
    const board=after.filter(c=>!c.reserve), pitch=s.pitch;
    const kept=before.filter(c=>!c.blind && board.some(t=>stationary(c,t,pitch)));
    if(kept.length<3 || board.some(c=>board.some(t=>t!==c && near(c,t,.85*pitch))))return false;
    const changed=before.filter(c=>!board.some(t=>t.face===c.face && near(c,t,.1*pitch)));
    const added=board.filter(t=>!before.some(c=>c.face===t.face && near(c,t,.1*pitch)));
    if(changed.length<4 || added.length<3 ||
       !changed.some(c=>!c.blind && added.some(t=>near(c,t,.04*pitch))))return false;
    const faces=input.tray.concat(after.map(c=>c.face));
    if(!after.some(c=>faces.filter(f=>f===c.face).length>=3 &&
        input.tray.length+2-input.tray.filter(f=>f===c.face).length<7))return false;
    if(game.matched)return s.mappedOrdinary && skippedLayers(game,board);
    // Without a template require an extra fixed top and a displacement
    // beyond a single 1/8-tile slide on the same stack axis.
    return kept.length>=4 && changed.some(c=>c.blind && added.some(t=>{
        const dx=Math.abs(c.x-t.x)/pitch, dy=Math.abs(c.y-t.y)/pitch;
        return Math.min(dx,dy)<.04 && Math.max(dx,dy)>.20 && Math.max(dx,dy)<.8;
    }));
}

// A mapped ordinary top has no stack depth, even if stripes appeared
// beside it. Every candidate still needs a complete projection below.
function stationary(c,t,pitch){
    if(!near(c,t,.035*pitch) || t.face!==c.face)return false;
    if(c.slot!=null && !c.blind)return true;
    if(c.slot==null && !!t.blind!==!!c.blind)return false;
    return c.stack?.remaining===t.stack?.remaining && c.rim?.count===t.rim?.count;
}

function ordinaryRetry(game,input,allowHidden=false){
    const s=game.session, old=game.frame?.view;
    if(!old || game.simulating || game.paid || input.confirmPick!=null || input.returned ||
       input.spent?.length || input.pendingShuffle || input.colorFaces?.length ||
       s.mode!=='ordinary' || s.activeGold || s.world.colors.known.size ||
       game.history?.pendingReveal!=null || Math.abs(input.pitch-s.pitch)>4)return null;
    const valid=c=>ordinary(c) || allowHidden && c.face===0 && c.parents.length &&
        !c.marked && c.gold==null && !c.stack?.bolts?.length;
    if(old.tray.length>=7 || input.tray.length>=7 || !old.tray.concat(input.tray).every(f=>f>=1 && f<=16) ||
       !old.cards.every(valid) || !input.cards.every(valid))return null;
    return old;
}

// A covered neighbour can look like several stripes for a single turn.
// Only correct the departing card, after two verified picks elsewhere
// saw the same plain top. Never count repeated scans as independent proof.
export function recoverPlainPick(game,input){
    const {earlierPick:earlier,beforePick,session:s,history}=game;
    if(game.matched || !earlier || !beforePick || game.pendingRepeat ||
       input.reviveUncertain || input.inferredRevival || input.repeatTray)return null;
    const old=ordinaryRetry(game,input);
    if(!old || Object.keys(old.items).some(k=>!!old.items[k]!==!!input.items[k]))return null;
    const before=tops(old), after=tops(input), pitch=s.pitch;
    if(before.length!==after.length+1 || after.filter(c=>!c.reserve && !c.blind).length<3)return null;
    const gone=before.filter(c=>!after.some(t=>near(c,t,.35*pitch)));
    if(gone.length!==1)return null;
    const [c]=gone;
    if(c.reserve || !c.blind || !(c.stack?.remaining>1 || c.rim?.count>1) ||
       !same(insert(old.tray,c.face),input.tray))return null;
    const rest=new Set(after);
    for(const other of before){
        if(other===c)continue;
        const peers=after.filter(t=>stationary(other,t,pitch));
        if(peers.length!==1 || !rest.delete(peers[0]))return null;
        if(other.blind && (other.rim?.dx!==peers[0].rim?.dx ||
            JSON.stringify(other.stack?.path)!==JSON.stringify(peers[0].stack?.path)))return null;
    }
    const plain=(view,pick)=>{
        if(near(c,pick,.35*pitch))return false;
        const peers=tops(view).filter(t=>near(c,t,.035*pitch));
        return peers.length===1 && peers[0].face===c.face && ordinary(peers[0]) &&
            !peers[0].blind && !peers[0].rim && !peers[0].stack;
    };
    if(!plain(earlier.view,earlier.picked) || !plain(beforePick,game.picked))return null;
    // A real stack can temporarily lose its stripes. Check earlier
    // verified surfaces as well, including the origin of a nearby slide.
    if(game.stackSites?.some(p=>near(c,p,.35*pitch)))return null;
    const frame=game.project(input,c);
    if(!frame)return null;
    // Preserve the raw event for replay. Learn and undo the ordinary card
    // only if both coordinate grids identify the same occurrence.
    const value={...c,blind:false};
    delete value.stack;
    delete value.rim;
    if(s.token(value)!==s.token(c) || history?.missingReveals(frame.view,value).length)return null;
    return {frame,card:{value,index:old.cards.indexOf(c)},hand:input.tray};
}

// Identical tops after one pick are ambiguous even if a hint pointed
// at one of them. Keep just one pending observation per verified frame.
export function repeatCandidates(game,input){
    const old=ordinaryRetry(game,input);
    if(!old)return null;
    const s=game.session, before=tops(old), after=tops(input);
    if(before.length!==after.length || !before.every(c=>after.filter(t=>stationary(c,t,s.pitch)).length===1))return null;
    const possible=before.filter(c=>same(insert(old.tray,c.face),input.tray));
    if(possible.length<2 || possible.length>16 || possible.some(c=>c.blind))return null;
    const candidates=possible.filter(c=>game.project(input,c));
    return candidates.length>1 ? {face:candidates[0].face,candidates,tray:input.tray} : null;
}

// In a continuously observed round a single transfer cannot put two
// layers in a reserve column. A visible survivor rules out that source.
export function singleBoardSource(game,input,pending){
    const s=game.session;
    if(!pending || !game.history?.file || game.matched ||
       !(s.items.move_out || s.items.revive) || input.reviveUncertain)return null;
    const left=pending.candidates.filter(c=>!c.reserve ||
        s.columns.get(Math.round(c.x/s.pitch))?.length!==1);
    if(left.length!==1 || left[0].reserve)return null;
    const value=left[0],frame=game.project(input,value);
    if(!frame || game.history.missingReveals(frame.view,value).length)return null;
    return {frame,card:{value,index:game.frame.view.cards.indexOf(value)},hand:input.tray};
}

// Once the reward has broken the slot mapping, an unchanged public
// position must agree even on covered faces and measured stack edges.
function sameSurface(old,input,pitch){
    if(old.cards.length!==input.cards.length)return false;
    const index=[],used=new Set();
    for(const c of old.cards){
        if(c.gold || c.marked)return false;
        let match=-1;
        for(const [i,t] of input.cards.entries()){
            if(c.parents.length!==t.parents.length || !stationary(c,t,pitch))continue;
            if(match!==-1 || used.has(i) || t.gold || t.marked ||
               c.rim?.dx!==t.rim?.dx ||
               JSON.stringify(c.stack?.path)!==JSON.stringify(t.stack?.path))return false;
            match=i;
        }
        if(match<0)return false;
        index.push(match);
        used.add(match);
    }
    // The detector may number the same cards in a different order.
    return old.cards.every((c,i)=>c.parents.every(p=>
        input.cards[index[i]].parents.includes(index[p])));
}

// A payout can leave two equal faces directly above one another. Use
// the original template only to exclude impossible stationary sources.
// No assigned layer, suggested target or estimated hole proves a pick.
export function paidBoardSource(game,input){
    const s=game.session,r=s.remaining,old=game.frame?.view;
    if(!old || !game.paid || !r?.template || !s.activeGold || game.simulating ||
       input.confirmPick!=null || input.spent?.length || input.returned ||
       input.pendingShuffle || input.reviveUncertain || input.inferredRevival ||
       input.repeatTray || input.colorFaces?.length || old.tray.length>=7 ||
       Math.abs(input.pitch-s.pitch)>4 ||
       !old.items || Object.keys(old.items).some(k=>!!old.items[k]!==!!input.items[k]))return null;
    const before=tops(old),after=tops(input);
    if(before.length!==after.length || before.length<2)return null;
    let accounted=old.cards.length+old.tray.length;
    for(const col of s.columns.values())accounted+=Math.max(0,col.length-1);
    const remaining=r.total-s.cleared;
    if(accounted>remaining)return null;
    const rest=new Set(after),possible=[];
    for(const c of before){
        const peers=after.filter(t=>stationary(c,t,s.pitch));
        if(peers.length!==1 || !rest.delete(peers[0]) ||
           c.marked || c.gold || peers[0].marked || peers[0].gold)return null;
        if(!same(insert(old.tray,c.face),input.tray))continue;
        if(c.blind && r.uniqueBlind(s,c,peers[0]))continue;
        if(c.blind || c.stack || c.rim || peers[0].stack || peers[0].rim)return null;
        if(c.reserve){
            // Two transfers can supply at most two cards per column.
            // A confirmed earlier pick (excluding undos) leaves at most
            // one, even when the payout discarded the reserve history.
            const column=Math.round(c.x/s.pitch),stack=s.columns.get(column);
            if(s.items.move_out || s.items.revive ||
               (stack?.length===1 && stack[0]?.face===c.face &&
                s.goldMap?.taken.some(t=>t.reserve && Math.abs(t.x-c.x)<.035*s.pitch &&
                    Math.round(t.x/s.pitch)===column)) ||
               (stack?.length===2 && stack[0]?.face && stack[0].face!==c.face))continue;
        }else{
            const count=r.copiesAt(s,c);
            if(count==null)return null;
            if(count===1)continue;
            if(accounted===remaining)return null;
        }
        possible.push(c);
    }
    if(possible.length>1 && !game.unplaced &&
       possible.every(c=>!c.reserve && c.face===possible[0].face) &&
       sameSurface(old,input,s.pitch)){
        // The tray and all public cards agree whichever of these board
        // sites supplied the face. Do not commit a location, remove a
        // blocker or learn a path. Keep both possibilities in the bound.
        const frame=game.project(input);
        if(frame)return {frame,faceOnly:possible[0].face};
    }
    if(possible.length!==1)return null;
    const value=possible[0];
    if(value.reserve){
        const stack=s.columns.get(Math.round(value.x/s.pitch));
        if(stack?.length!==2 || stack[0]?.face!==value.face || stack[1]?.face!==value.face)return null;
    }
    const frame=game.project(input,value);
    return frame ? {frame,card:{value,index:old.cards.indexOf(value)},hand:input.tray} : null;
}

export function undoUnplaced(game,input){
    const before=game.unplaced,old=game.frame?.view,s=game.session;
    if(!before || !old || !game.paid || !s.remaining?.template ||
       !s.items.undo || input.spent?.length!==1 || input.spent[0]!=='undo' ||
       input.pendingShuffle || input.reviveUncertain || input.inferredRevival ||
       input.confirmPick!=null || input.returned || Math.abs(input.pitch-s.pitch)>4 ||
       !same(before.tray,input.tray) || old.tray.length!==input.tray.length+1 ||
       !sameSurface(before,input,s.pitch) || !sameSurface(old,input,s.pitch))return null;
    const frame=game.project(input);
    return frame ? {frame,item:'undo',undoUnplaced:true} : null;
}

// Two identical picks at one site are indistinguishable from picks at two
// separate sites unless an exact layout can rule out every alternative.
// Re-project both layers from scratch, including during checkpoint replay.
export function followRepeat(game,input,waiting){
    if(!game.matched || input.tray.length>=7 || input.spent?.length ||
       input.returned || input.pendingShuffle || input.confirmPick!=null ||
       !input.cards.every(ordinary) || input.colorFaces?.length)return null;
    const old=game.frame.view, pitch=game.session.pitch;
    const middle=input.repeatTray??waiting?.tray;
    if(!Array.isArray(middle))return null;
    const interim={...input,cards:old.cards,tray:middle};
    const pending=waiting??repeatCandidates(game,interim);
    if(!pending || !same(insert(middle,pending.face),input.tray) ||
       game.session.mode!=='ordinary' || game.session.activeGold ||
       Math.abs(pitch-input.pitch)>4 || game.history?.pendingReveal!=null ||
       pending.candidates.some(c=>c.reserve))return null;
    const now=tops(input), before=tops(old);
    if(now.length!==before.length-1 || now.length<3)return null;
    const gone=before.filter(c=>!now.some(t=>stationary(c,t,pitch)));
    if(gone.length!==1 || !pending.candidates.includes(gone[0]))return null;
    const [site]=gone, {round,session}=game;
    let solution=null;
    for(const first of pending.candidates){
        const projected=game.project(interim,first);
        if(!projected)return null;
        const second=tops(projected.view).find(c=>near(c,site,pitch*.035));
        if(!second || second.blind || second.face!==first.face)continue;
        const taken=new Set(round.taken).add(first.slot).add(second.slot);
        const frame=round.project({...input,pitch},taken);
        if(!frame)continue;
        if(solution)return null;
        const id=session.token(first), nextId=session.token(second);
        const cards=session.observation.v.cards.map(c=>c.id===id?{...c,id:nextId}:c);
        solution={frame,repeatTray:middle,gap:[
            {card:first,id,tray:old.tray},
            {card:second,id:nextId,tray:middle,cards}
        ]};
    }
    return solution?.gap[0].card===site ? solution : null;
}

export function comparePicks(game,input,pending){
    const old=game.frame.view, pitch=game.session.pitch;
    const before=tops(old), after=tops(input);
    const changed=before.filter(c=>!after.some(n=>near(c,n,.1*pitch) && n.face===c.face));
    const revealed=after.filter(c=>!before.some(n=>near(c,n,.1*pitch) && n.face===c.face));
    const reserve=cards=>cards.filter(c=>c.reserve).sort((a,b)=>a.x-b.x).map(c=>c.face);
    const reason=game.history?.pendingReveal!=null ? 'color' :
        pending ? 'repeat' : input.spent?.length || !same(reserve(before),reserve(after)) ? 'transfer' :
        game.awaitingMove ? 'motion' : changed.length || revealed.length ? 'board' : 'tray';
    return {pitch,before:before.map(point),after:after.map(point),beforeTray:old.tray,afterTray:input.tray,
        lost:changed.map(point),revealed:revealed.map(point),
        candidates:pending?.candidates.map(point)??[],reason};
}
