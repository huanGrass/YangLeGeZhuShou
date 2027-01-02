// Keep one verified game per panel. The player alone operates the game.
import {HintSession} from './screen_hint_session.mjs';
import {ManualHistory,isOpening,matchesOpening} from './screen_learning.mjs';
import {attachCloud} from './cloud_map.mjs';
import {fillsTray} from './lightning.mjs';
import {canResumeVisible} from './pick_recovery.mjs';
import {estimatePicks,estimateAfterRevival,refineEstimate,calibrationInfo,projectedAdvice} from './auto_calibration.mjs';

const folder='maps';
let game=null, partial=null;
function newOpening(input) {
    if (!isOpening(input)) return false;
    const last=(partial??game)?.frame?.view;
    if (!last) return true;
    // An ordinary triple can empty the tray. Only switch automatically on a
    // clear board replacement (such as the introduction to level two).
    const tops=last.cards.filter(c=>!c.parents.length && !c.reserve);
    const ready=input.cards.filter(c=>!c.parents.length);
    if (tops.length<=1 && last.tray.length===2 && ready.length>2) return true;
    const survivors=tops.filter(c=>ready.some(n=>n.face===c.face &&
        Math.max(Math.abs(c.x-n.x),Math.abs(c.y-n.y))<input.pitch*.12));
    // A gap can expose several new tops at once. If most of the previous
    // surface is still here, an empty tray alone cannot establish a new game.
    return ready.length>tops.length+2 && survivors.length*2<tops.length;
}

// Empty trays are common after a triple. A settled, untouched opening
// replaced by a substantially larger layout with almost no common sites
// is a level change, even when the tutorial's final picks were not observed.
function replacedOpening(last,input) {
    const prev=last?.frame?.view;
    if(!prev || last.steps!==0 || !isOpening(prev) || !isOpening(input) ||
       input.spent?.length || last.awaitingMove)return false;
    const before=prev.cards.filter(c=>!c.parents.length);
    const after=input.cards.filter(c=>!c.parents.length);
    if(after.length<Math.max(before.length+5,before.length*1.6))return false;
    const overlap=before.filter(c=>after.some(n=>
        Math.max(Math.abs(c.x-n.x),Math.abs(c.y-n.y))<input.pitch*.2));
    return overlap.length*2<before.length;
}

// Only after a scene change and a failed legal continuation. A replay can
// have exactly the same number of tops as the previous game, or even fewer.
function restartedAfterExit(last,input) {
    const prev=last?.frame?.view;
    if(!input.returned || !prev || !isOpening(input) || input.spent?.length ||
       last.awaitingMove || last.history?.pendingReveal) return false;
    const before=prev.cards.filter(c=>!c.parents.length && !c.reserve);
    const after=input.cards.filter(c=>!c.parents.length);
    const sameSite=(c,p)=>Math.max(Math.abs(c.x-p.x),Math.abs(c.y-p.y))<input.pitch*.15;
    const shared=after.filter(c=>before.some(p=>p.face===c.face && sameSite(c,p)));
    if(shared.length*4>=Math.min(before.length,after.length))return false;
    // A long pause can also lead to a nearly empty endgame. Prefer the
    // actual opening geometry. For a different map, require a large,
    // distinct layout, not a shuffle of the surviving sites.
    if(matchesOpening(last.history?.anchor,input))return true;
    if(after.length<Math.max(12,before.length*.75) ||
       new Set(after.map(c=>c.face)).size<4)return false;
    const overlap=after.filter(c=>before.some(p=>sameSite(c,p)));
    return overlap.length*4<Math.min(before.length,after.length);
}

// A capture may jump directly between two deals, even from a larger
// mid-game board. Only consider this *after* trying the legal continuation.
// The entire new surface must fit one published layout. A shuffle, an
// ordinary clear or a few reclassified stripes cannot establish a restart.
function freshLayout(last,input) {
    const prev=last?.frame?.view;
    if(!prev || !isOpening(input) || input.spent?.length || input.pendingShuffle ||
       input.confirmPick!=null || input.victory)return false;
    const before=prev.cards.filter(c=>!c.parents.length && !c.reserve);
    const after=input.cards.filter(c=>!c.parents.length);
    if(after.length<12 || new Set(after.map(c=>c.face)).size<4)return false;
    const near=(a,b)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<.18*input.pitch;
    const shared=after.filter(c=>before.some(b=>b.face===c.face && near(b,c))).length;
    if(shared*4>=after.length)return false;
    const overlap=after.filter(c=>before.some(b=>near(b,c))).length;
    if(overlap*4>=after.length*3)return false;
    if(attachCloud({},input))return true;
    // Without a map require a real scene boundary and an occupied old
    // tray, plus a near-total replacement of a substantial board.
    return !!input.returned && prev.tray.length>=3 && before.length>=12 &&
        after.length*4>=before.length*3 && overlap*3<after.length;
}

// A menu may cover a whole row during the initial deal. Only complete an
// untouched, empty opening when every old playable face is still in place.
// This is a better observation of step zero, not a restart or a move.
function completesOpening(last,input) {
    const prev=last?.frame?.view;
    if(!prev || last.steps!==0 || !isOpening(prev) || !isOpening(input) ||
       input.spent?.length || input.pendingShuffle || last.awaitingMove ||
       last.history?.pendingReveal || Math.abs(prev.pitch-input.pitch)>4)return false;
    const before=prev.cards.filter(c=>!c.parents.length);
    const after=input.cards.filter(c=>!c.parents.length);
    return before.length>=5 && after.length>before.length &&
        before.every(p=>after.some(c=>p.face===c.face && !!p.blind===!!c.blind &&
            Math.max(Math.abs(c.x-p.x),Math.abs(c.y-p.y))<input.pitch*.12));
}

function recommend(input,Session,auto) {
    if (input.victory) {
        const result=!partial && game?.finish();
        game=partial=null;
        return result || {complete:false};
    }
    if ('layout' in input) throw Error('截图评分不接受外部地图');
    // A slow download can finish after the first frame. Only re-evaluate
    // the same untouched opening, never switch maps after a confirmed pick.
    if(input.cloudChanged && game?.steps===0 && isOpening(input) &&
       matchesOpening(game.history?.anchor,input) && !game.awaitingMove &&
       !game.history.pendingReveal && !input.pendingShuffle && !input.undoFace){
        const history=new ManualHistory(folder,input);
        if(attachCloud(history,input) || game.history.original?.cloud)
            game=new Session(input,history);
    }
    delete input.cloudChanged;
    if(!auto && partial?.calibrated){
        const prior=partial.interrupted;
        if(prior){
            game=prior.history ? prior : null;
            partial=game ? null : prior;
        }else{
            partial.calibrated=false;
            partial.estimate=null;
        }
    }
    // A single transfer cannot spend both items. Keep the verified board
    // until the button and reserve agree, including on a visible seventh pick.
    const last=game??partial;
    if(last?.retry && input.spent?.includes('revive') && input.spent.includes('move_out'))
        return last.retry(input);
    if (game) {
        const result=game.acceptSequence?.(input)??game.advise(input);
        if (result) {
            partial=null;
            return result;
        }
    } else if (partial?.retry) {
        // A transient scan may revert to the verified board before the
        // player acts. The suspended session still owns its exact history.
        const prior=partial.interrupted;
        const retryOrigin=prior && partial.estimate && partial.steps<3 &&
            (partial.frame.view.tray.length!==input.tray.length ||
             partial.frame.view.tray.some((f,i)=>input.tray[i]!==f) ||
             JSON.stringify(partial.frame.view.cards)!==JSON.stringify(input.cards));
        if(prior && !input.spent?.length && !input.pendingShuffle && !input.returned &&
           (retryOrigin || !partial.steps && prior.frame.view.tray.length===input.tray.length &&
            prior.frame.view.tray.every((f,i)=>input.tray[i]===f))){
            const resumed=prior.advise(input);
            if(resumed){
                game=prior.history ? prior : null;
                partial=game ? null : prior;
                return {...resumed,recalibrated:true};
            }
        }
        const refined=refineEstimate(partial,input);
        const previousSteps=partial.steps;
        const result=partial.advise(input);
        if (result) {
            if(partial.calibrated){
                if(refined)partial.estimate=refined;
                else if(result.usedItem || (result.steps!==previousSteps &&
                    partial.estimate?.paths[0].taken))partial.estimate=null;
                if(result.steps>=3 || result.usedItem || !partial.estimate && result.steps)
                    partial.interrupted=null;
            }else if(result.steps || result.usedItem)partial.interrupted=null;
            return result;
        }
    }
    // An unchanged empty tray alone cannot distinguish a late animation
    // from a replay. Keep the last verified still until a confirmed opening.
    const completed=completesOpening(last,input);
    if (completed || restartedAfterExit(last,input) || freshLayout(last,input) ||
        (newOpening(input) && (!last?.retry || last.frame?.view.tray.length ||
                              replacedOpening(last,input)))) {
        if(last && !completed){
            input.items={revive:true,move_out:true,undo:true,shuffle:true};
            delete input.reviveUncertain;
            delete input.reviveOverride;
            delete input.inferredRevival;
            input.undoFace=null;
            input.pendingShuffle=false;
            input.spent=[];
            input.colorFaces=[...new Set(input.cards.filter(c=>c.marked && !c.parents.length)
                .map(c=>c.face))].sort((a,b)=>a-b);
        }
        const history=new ManualHistory(folder,input);
        attachCloud(history,input);
        game=new Session(input,history);
        partial=null;
        const result=game.advise(input);
        return last && !completed ? {...result,newOpening:true} : result;
    }
    // Never record a guessed sequence between two distant observations.
    // Use the same history-free player as a mid-game join. The saved
    // round stays untouched and no stale undo target or prefix carries over.
    const estimate=auto && last?.retry ?
        estimatePicks(last,input) ?? estimateAfterRevival(last,input) : null;
    if(last?.retry && (estimate || canResumeVisible(last,input))){
        const current={...input,undoFace:null};
        const local=new Session(current);
        if(last.session.activeGold)local.resumeGold(last,current);
        const result=local.advise(current);
        if(result?.index!=null && !result.item && !result.issue){
            // Keep the original session available for independent proof.
            // retry retains the tray needed to verify a later double pick.
            if(estimate)last.retry(input);
            local.interrupted=last.interrupted??last;
            local.rejoinedAt=last.rejoinedAt??last.steps;
            local.calibrated=auto;
            local.estimate=last.rejoinedAt==null ? estimate : null;
            game=null;
            partial=local;
            return {...result,resumedVisible:true,risk:result.risk??(estimate ?
                '已按当前牌面校准，继续核对上一步' : '部分步骤未确认，按当前牌面继续提示')};
        }
    }
    // A gap or an ambiguous transition must not advance the last verified
    // board. A later observation may still identify the missing action.
    if (last?.retry) return last.retry(input);
    let result=partial?.advise(input);
    if (!result) {
        partial=new Session(input);
        result=partial.advise(input);
    }
    return {...result,outOfSync:!!game,verifiedSteps:game?.steps??result.steps};
}

export function createRunner(Session) {
    const log=new Session.Checkpoint(folder,Session);
    return input=>{
        log.windowed=!!input.windowed;
        delete input.windowed;
        // A display preference can change on a duplicate observation.
        // Keep both the setting and the resulting plan out of the replay log.
        const multiStep=input.multiStep===true;
        delete input.multiStep;
        const auto=input.autoCalibrate===true;
        delete input.autoCalibrate;
        const ignoreOffer=input.ignoreOffer===true;
        delete input.ignoreOffer;
        // This proof belongs only to a verified checkpoint event. Live
        // observations must supply the actual intervening frame.
        delete input.repeatTray;
        const restored=!game && !partial && log.restore(input,multiStep);
        if(restored)game=restored;
        if(ignoreOffer && (game??partial)){
            (game??partial).expected=null;
            (game??partial).offer=null;
        }
        let result=recommend(input,Session,auto);
        if(partial?.rejoinedAt!=null)result.rejoinedAt=partial.rejoinedAt;
        if(partial?.calibrated && !result.outOfSync){
            result={...projectedAdvice(partial,Session,result),...calibrationInfo(partial)};
        }
        log.record(game,input,result);
        if(restored){
            result.restoredItems={...input.items};
            // Give the UI worker the verified baseline for further retries.
            // The conflicting screen itself was never committed.
            if(result.outOfSync)result.restoredFrame=log.lastVerified;
            if(input.reviveOverride)result.reviveOverride=true;
            if(input.reviveUncertain)result.reviveUncertain=true;
        }
        // Keep only the current offer. An unreadable observation cannot
        // overwrite the expected states of the last verified board.
        if(result && !result.outOfSync){
            let advice=(game??partial)?.prepareMoves?.(result,!!game && multiStep) ?? result;
            // Compare the final screenshot index, after projected picks and
            // retained multi-step offers have replaced the original score.
            if(advice.index!=null && input.tray.length===6 && !advice.item && !advice.awaitingMove){
                advice={...advice,needsRevive:fillsTray(input.tray,input.cards[advice.index],
                    advice.collected,advice.lightningGoal)};
            }
            if(!game?.matched)return advice;
            // Use screenshot indices, not template IDs. Keep raw detections
            // intact for replay and never reuse these indices on a failed scan.
            const {view,index}=game.frame;
            const mappedStacks=index.filter((_,i)=>{
                const c=view.cards[i];
                return !c.reserve && !c.parents.length && c.blind;
            });
            return {...advice,mappedStacks};
        }
        return result;
    };
}
