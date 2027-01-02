import {insert} from './screen_hint_session.mjs';
import {TemplateRound} from './screen_template.mjs';

const tops=view=>view.cards.filter(c=>!c.parents.length);
const same=(a,b)=>a.length===b.length && a.every((v,i)=>b[i]===v);
const near=(a,b,d)=>!!a.reserve===!!b.reserve &&
    Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<d;

// A recommendation is a tie breaker, never evidence of an actual tap.
// All paths stay outside the verified session, the map and the replay log.
export function estimatePicks(game,input){
    const old=game.frame?.view,s=game.session,p=s.pitch;
    if(!old || game.simulating || game.history?.pendingReveal!=null ||
       game.pendingBonus?.() || input.returned || input.confirmPick!=null ||
       input.pendingShuffle || input.spent?.length || input.reviveUncertain ||
       input.colorFaces?.length || s.mode==='color' || Math.abs(input.pitch-p)>.02*p ||
       old.tray.length>=7 || input.tray.length>=7 || same(old.tray,input.tray) ||
       input.tray.some((v,i)=>i-input.tray.indexOf(v)>1) ||
       Object.keys(s.items).some(k=>!!s.items[k]!==!!input.items[k]))return null;
    const before=tops(old), after=tops(input);
    const unsafe=c=>!c.face || c.marked || c.gold>0 || c.stack?.bolts?.length;
    if(before.some(unsafe) || after.some(unsafe) ||
       after.some(c=>after.some(t=>c!==t && near(c,t,.85*p))))return null;
    const fixed=(a,b)=>a.face===b.face && near(a,b,.07*p);
    const missing=before.filter(c=>!after.some(t=>fixed(c,t)));
    const exposed=after.filter(c=>!before.some(t=>fixed(c,t)));
    if(missing.length>3 || missing.some(c=>c.reserve) || exposed.some(c=>c.reserve) ||
       before.filter(c=>!c.reserve && !c.blind && !missing.includes(c)).length<3 ||
       exposed.some(t=>!missing.some(c=>near(c,t,.98*p))))return null;

    // A +1 / -2 hand delta can also arise after several unseen moves.
    // Only model a short path of previously selectable, distinct cards.
    const count=(input.tray.length-old.tray.length+9)%3 || 3;
    if(missing.length>count || count>1 && missing.length<count-1)return null;
    // A late join can have an unknown second reserve row. Do not
    // infer that a stationary board twin supplied that reserve face.
    if(!missing.length && before.some(c=>c.reserve &&
        same(insert(old.tray,c.face),input.tray)))return null;
    const plan=game.expected?.view===old ? game.expected.steps[count-1] : null;
    const expected=plan?.path && same(plan.tray,input.tray) ? plan.path : null;
    const possible=before.filter(c=>!c.reserve && c.face<=16 &&
        (missing.includes(c) || (expected?.length===1 && expected[0].card===c &&
         c.blind && after.some(t=>fixed(c,t) && t.blind)) ||
         !c.blind && !c.stack && !c.rim &&
         !(game.paid && s.remaining?.copiesAt(s,c)===1)));
    const paths=[];
    // At most one unchanged site can have supplied a repeated face.
    function visit(path,hand,left){
        if(path.length===count){
            if(left.length || !same(hand,input.tray))return;
            let taken=null;
            if(game.matched){
                taken=new Set(game.round.taken);
                for(const c of path)taken.add(c.slot);
                if(!game.round.project(input,taken))return;
            }
            const preferred=!!expected && path.every((c,i)=>expected[i].card===c);
            paths.push({path,taken,preferred});
            return;
        }
        if(hand.length>=7)return;
        const pool=count-path.length===left.length ? left : possible;
        for(const c of pool){
            if(path.includes(c))continue;
            visit([...path,c],insert(hand,c.face),left.filter(t=>t!==c));
        }
    }
    visit([],old.tray,missing);
    if(!paths.length || paths.length>24)return null;
    paths.sort((a,b)=>Number(b.preferred)-Number(a.preferred));
    return {paths,count,at:game.steps};
}

// A top missing from the post-revival capture can reappear away from
// the next pick. Its position is not proof that this pick uncovered it.
// Keep the verified checkpoint and start a provisional local segment.
export function estimateAfterRevival(game,input){
    const old=game.frame?.view,s=game.session,p=s.pitch;
    if(!old || game.simulating || game.awaitingMove || game.history?.pendingReveal!=null ||
       s.activeGold || game.paid || input.returned || input.confirmPick!=null ||
       input.pendingShuffle || input.spent?.length || input.reviveUncertain ||
       input.reviveOverride || input.repeatTray || s.items.revive || input.items.revive ||
       old.tray.length!==4 || input.tray.length!==5 || Math.abs(input.pitch-p)>.02*p ||
       Object.keys(s.items).some(k=>!!s.items[k]!==!!input.items[k]))return null;
    const before=tops(old),after=tops(input);
    if(before.length!==after.length || before.filter(c=>c.reserve).length!==3 ||
       before.concat(after).some(c=>!c.face || c.face>16 || c.gold!=null || c.stack?.bolts?.length) ||
       after.some(c=>after.some(t=>c!==t && near(c,t,.85*p))))return null;
    const fixed=(a,b)=>near(a,b,.07*p) && a.face===b.face && !!a.marked===!!b.marked &&
        !!a.blind===!!b.blind && a.stack?.remaining===b.stack?.remaining &&
        a.rim?.count===b.rim?.count;
    const missing=before.filter(c=>!after.some(t=>fixed(c,t)));
    const added=after.filter(t=>!before.some(c=>fixed(c,t)));
    if(missing.length!==1 || added.length!==1 ||
       before.filter(c=>!c.reserve && !c.blind).length<4)return null;
    const [pick]=missing,[extra]=added;
    if(pick.reserve || pick.blind || pick.stack || pick.rim || extra.reserve ||
       extra.blind || extra.marked || extra.stack || extra.rim || near(pick,extra,p) ||
       !same(insert(old.tray,pick.face),input.tray))return null;
    let taken=null;
    if(game.matched){
        taken=new Set(game.round.taken).add(pick.slot);
        if(!game.round.project(input,taken))return null;
    }
    const preferred=game.expected?.view===old && game.expected.steps[0]?.path?.[0]?.card===pick;
    return {paths:[{path:[pick],taken,preferred}],count:1,at:game.steps};
}

// Score the leading hypothesis with its own remaining slots. Only a
// visible pick may cross back to the local adviser. The trial owns no
// persistence, supply history, undo target or learned hidden faces.
export function projectedAdvice(local,Session,result){
    const hypothesis=local.estimate?.paths[0], source=local.interrupted;
    if(!hypothesis?.taken || !source?.session.mappedOrdinary ||
       !hypothesis.preferred && local.estimate.paths.length>1 ||
       result.index==null || result.item || result.outOfSync || result.awaitingMove)return result;
    const input=local.frame.view;
    if(input.cards.some(c=>c.reserve))return result;
    if(local.trial?.frame!==local.frame){
        const round=new TemplateRound(source.round.slots,source.session.pitch);
        round.taken=new Set(hypothesis.taken);
        if(!round.project(input))return result;
        const trial=new Session(input,{round,verify(){},update(){}});
        const s=trial.session;
        s.cleared=source.session.cleared+round.taken.size-source.round.taken.size+
            source.frame.view.tray.length-input.tray.length;
        for(const slot of round.taken)s.base.memory.live[slot]=0;
        const next=trial.advise({...input,undoFace:null});
        local.trial={frame:local.frame,next};
    }
    const next=local.trial.next;
    if(next?.index==null || next.item || next.risk || next.awaitingMove)return result;
    return {...result,index:next.index,scores:next.scores,scoreMode:next.scoreMode,
        projected:true};
}

// Re-project each alternative against later observations. A different
// surviving branch can supersede the gold frame, never the checkpoint.
export function refineEstimate(local,input){
    const estimate=local.estimate, round=local.interrupted?.round;
    if(!estimate || !round?.slots || !estimate.paths[0].taken ||
       input.spent?.length || input.pendingShuffle || input.returned)return null;
    const old=local.frame.view;
    if(same(old.tray,input.tray))return null;
    const paths=[];
    for(const prior of estimate.paths){
        const frame=round.project(old,prior.taken);
        if(!frame)continue;
        for(const c of tops(frame.view)){
            if(c.reserve || !same(insert(old.tray,c.face),input.tray))continue;
            const taken=new Set(prior.taken).add(c.slot);
            const next=round.project(input,taken);
            if(!next)continue;
            const now=tops(next.view);
            if(tops(frame.view).some(t=>t!==c && !now.some(n=>n.face===t.face &&
                (t.reserve ? near(t,n,.08*round.pitch) : n.slot===t.slot))))continue;
            paths.push({...prior,taken});
            if(paths.length>24)return null;
        }
    }
    return paths.length ? {...estimate,paths} : null;
}

export function calibrationInfo(local){
    const e=local.estimate;
    if(!e)return {calibration:'visible'};
    const best=e.paths[0];
    return {calibration:best.preferred?'recommended':'estimated',
        estimatedSteps:e.at+e.count+local.steps,
        alternatives:e.paths.length,
        estimatedPicks:best.path.map(c=>[c.x,c.y,c.face])};
}
