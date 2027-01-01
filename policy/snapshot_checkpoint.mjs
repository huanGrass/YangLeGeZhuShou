// One replaceable local checkpoint per capture source. Store only
// observations that the session accepted, never pixels or an unverified move.
import {existsSync,mkdirSync,readFileSync,renameSync,statSync,unlinkSync,writeFileSync} from './storage.mjs';
import {fileHash,randomUUID} from './storage.mjs';
import {join} from './storage.mjs';
import {ManualHistory,isOpening} from './screen_learning.mjs';

const maxBytes=12*1024*1024;
const tops=view=>view.cards.filter(c=>!c.parents.length);
const same=(a,b)=>a.length===b.length && a.every((x,i)=>x===b[i]);

function compatible(last,input) {
    if(!last || !Array.isArray(last.cards) || Math.abs(last.pitch-input.pitch)>4)return false;
    const old=tops(last),now=tops(input);
    const shared=old.filter(c=>now.some(n=>n.face===c.face && !!n.reserve===!!c.reserve &&
        Math.max(Math.abs(c.x-n.x),Math.abs(c.y-n.y))<.10*last.pitch)).length;
    if(same(last.tray,input.tray))return shared===old.length && shared===now.length;
    // This only selects a candidate. The full transition check below must
    // independently prove a unique legal move from the saved board.
    return !isOpening(input) && shared>=3 && shared>=old.length-1;
}

// A verified triple can redraw several marked tops between the last
// capture and a restart. Require the full template and the normal unique
// transition proof, then check every survivor at its original site.
function matchedRedraw(game,input,change) {
    const s=game.session, pick=change.card?.value;
    if(!game.matched || !s.mappedColor || !s.world?.colors?.complete ||
       game.history?.original?.cloud?.mode!=='color' || !pick || change.item ||
       input.spent?.length || input.pendingShuffle || input.confirmPick!=null ||
       input.returned || input.reviveUncertain || input.inferredRevival || isOpening(input))return false;
    const prior=game.frame.view, colors=s.world.colors;
    if(input.tray.length!==prior.tray.length-2 ||
       prior.tray.filter(f=>f===pick.face).length!==2)return false;
    let anchors=0,changed=0;
    const now=tops(change.frame.view);
    for(const c of tops(prior)){
        if(c===pick)continue;
        const sameSite=now.filter(t=>!!t.reserve===!!c.reserve && (c.reserve || t.slot===c.slot) &&
            Math.max(Math.abs(t.x-c.x),Math.abs(t.y-c.y))<.10*s.pitch);
        if(sameSite.length!==1)return false;
        const [t]=sameSite;
        if(c.face===t.face){
            if(!c.reserve && !colors.known.has(c.slot))anchors++;
        }else{
            if(c.reserve || !c.marked || !t.marked || !colors.known.has(c.slot) ||
               colors.fixed.has(c.slot) || !game.mayRecolor(c,t,pick,null,input))return false;
            changed++;
        }
    }
    return anchors>=3 && changed>0;
}

// Either transfer can cover the entire reserve left by the other while the app
// is closed. transition() must already have proved the tray transfer with
// all three new faces. Require a bijection on the surviving main board.
function coveredReserve(last,input,items,change) {
    const other=change.item==='move_out' ? 'revive' : 'move_out';
    if(!['move_out','revive'].includes(change.item) ||
       items?.[change.item]!==true || items[other]!==false ||
       !tops(last).some(c=>c.reserve))return false;
    const board=view=>tops(view).filter(c=>!c.reserve);
    const old=board(last),left=new Set(board(input));
    const near=(a,b)=>Math.max(Math.abs(a.x-b.x),Math.abs(a.y-b.y))<.10*last.pitch;
    // The revival dialog may hide the seventh pick. Only allow a single
    // disappearance or the unique forward slide verified by transition().
    const pick=change.card?.value;
    if(pick){
        if(change.item!=='revive' || last.tray.length!==6 || pick.reserve)return false;
        const candidates=old.filter(c=>c.face===pick.face && near(c,pick));
        if(candidates.length!==1)return false;
        old.splice(old.indexOf(candidates[0]),1);
        if(change.slide){
            const moved=[...left].filter(c=>c.blind && c.face===pick.face &&
                Math.max(Math.abs(c.x-pick.x),Math.abs(c.y-pick.y))<.20*last.pitch);
            if(moved.length!==1)return false;
            left.delete(moved[0]);
        }
    }
    if(old.length<3 || left.size!==old.length)return false;
    for(const c of old){
        const matches=[...left].filter(n=>n.face===c.face && near(c,n));
        if(matches.length!==1)return false;
        left.delete(matches[0]);
    }
    return true;
}

export class SnapshotCheckpoint {
    constructor(folder,Session) {
        this.folder=folder;
        this.file=join(folder,'round-v1.json');
        this.Session=Session;
    }
    // Freeze each accepted frame once. The saved file is still a complete
    // v1 JSON object, and restore replays every event before caching it.
    begin(game,{version,prior,events,...state}){
        const encoded=events.map(event=>JSON.stringify(event));
        this.game=game;
        this.header={version,prior};
        this.encodedEvents=encoded;
        this.state=state;
    }
    get lastVerified() { return JSON.parse(this.encodedEvents.at(-1)); }

    serialize(){
        // Only join fragments produced by JSON.stringify. Keep the order of
        // v1 fields, including window-specific metadata after the steps.
        const first=JSON.stringify(this.header),last=JSON.stringify(this.state);
        return first.slice(0,-1)+',"events":['+this.encodedEvents.join(',')+'],'+last.slice(1);
    }
    restore(input,multiStep=false) {
        if(!existsSync(this.file) || input.victory || 'layout' in input)return null;
        try {
            if(statSync(this.file).size>maxBytes)return null;
            const log=JSON.parse(readFileSync(this.file,'utf8'));
            const events=log.events;
            if(log.version!==1 || !Array.isArray(events) || !events.length || events.length>1024 ||
               !Number.isSafeInteger(log.steps) || log.steps<0 || !isOpening(events[0]))return null;
            const last=events.at(-1);
            // Step zero must recheck today's publication, including after midnight.
            if(log.prior?.cloud && !log.steps && isOpening(input))return null;
            const normal=compatible(last,input);
            if(!normal && (Math.abs(last.pitch-input.pitch)>4 ||
               tops(input).length<tops(last).length-15 || tops(input).length>tops(last).length+45))return null;
            const current=new ManualHistory(this.folder,events[0]);
            // A second window may have learned more about the same opening.
            // Replay only our own prior and events, keeping the old write
            // version so this session cannot replace the newer shared map.
            if(!current.file)return null;
            if(this.windowed){
                if(current.file!==log.mapFile || !Object.hasOwn(log,'mapHash'))return null;
            }else if(fileHash(current.file)!==log.mapHash)return null;
            // Rebuild from the original opening and its *pre-round* map.
            // During replay a failed match must never change the live map.
            const h=new ManualHistory(this.folder,events[0],log.prior);
            if(!h.file || !!h.original!==!!log.prior)return null;
            h.file=current.file;
            if(this.windowed)h.sharedHash=log.mapHash;
            h.save=()=>{};
            const game=new this.Session(events[0],h);
            let result;
            for(const [i,event] of events.entries()){
                if(!Array.isArray(event.cards) || event.cards.length>1024 || 'layout' in event)return null;
                // Rebuild every observation and validate every transition.
                // A following single pick or triple supersedes the old hint.
                // Undo and item choices can depend on the previous proposal.
                const next=events[i+1];
                const delta=next?.tray?.length-event.tray.length;
                // Old grouped offers depend on the ranking used to generate
                // their intermediate frames. Only replay needs that ranking.
                game.session.legacyBatch=!!event.batch;
                game.session.replayingPick=(delta===1 || delta===-2) &&
                    !next.spent?.length && !next.pendingShuffle && !event.batch;
                // advise can normalize the stack measurements. Keep the raw
                // evidence in the log for subsequent restores.
                result=game.advise({...event});
                if(!result || result.outOfSync || !result.learning)return null;
            }
            game.intermediate=null;
            if(game.steps!==log.steps)return null;
            const next={...input,items:{...log.items}};
            // Restore explicit corrections, but do not let an old default
            // overrule a visible reserve with move-out still available.
            delete next.reviveUncertain;
            if(last.reviveOverride && log.items.revive){
                next.reviveOverride=true;
                delete next.inferredRevival;
            }else if(last.reviveUncertain && log.items.revive){
                next.reviveUncertain=true;
            }
            const sameTray=same(last.tray,next.tray);
            if(sameTray){
                next.undoFace=last.undoFace;
                next.pendingShuffle=last.pendingShuffle;
            }
            if(game.possibleMoveOut && normal && log.items.move_out && input.items.move_out===false &&
               input.dimmedItems?.includes('move_out') && !next.spent?.length &&
               (sameTray || next.tray.length===last.tray.length+1)){
                next.spent=['move_out'];
                next.items.move_out=false;
            }
            if(last.batch)game.restoreLegacyOffer(last,result);
            game.session.legacyBatch=false;
            // Only verified observations are persisted. Rebuild a proposal
            // from the last replayed view, never from untrusted saved picks.
            if(!last.batch)game.prepareMoves?.(result,multiStep);
            // A payout can be the first image after restarting. Its separate
            // evidence check is read-only; recommend will apply it exactly once.
            if(!game.bonusEvidence?.(next) && !game.checkSequence(next)){
                const change=game.transition(next);
                // A missed move-out followed by a pick can look exactly like
                // a revival. Keep both signals, as during live observation.
                if(change?.item==='revive' && log.items.move_out &&
                   input.items.move_out===false && input.dimmedItems?.includes('move_out'))
                    next.spent=['move_out','revive'];
                // A verified split takes priority over a move-out button
                // that has not darkened yet on the first frame after restart.
                if(change?.item==='move_out')delete next.inferredRevival;
                if(!change?.gap){
                    // The tray can arrive before the stack moves. Restore
                    // the verified position, not a pick from an old offset.
                    const pending=normal && game.awaitingMove && game.frame?.passive &&
                        !next.spent?.length && !same(last.tray,next.tray) &&
                        JSON.stringify(last.cards)===JSON.stringify(next.cards);
                    if((!change?.frame && !pending) || (!log.steps && isOpening(input)))return null;
                    if(!normal && !coveredReserve(last,next,log.items,change) &&
                       !matchedRedraw(game,next,change))return null;
                }
            }
            if(next.inferredRevival && log.items.move_out){
                next.items.revive=false;
                delete next.reviveUncertain;
            }
            delete h.save;
            this.begin(game,log);
            delete input.reviveUncertain;
            delete input.inferredRevival;
            Object.assign(input,next);
            return game;
        } catch {
            // An incompatible, incomplete or damaged checkpoint is not a
            // reason to refuse an independent reading of the visible board.
            return null;
        }
    }
    record(game,input,result) {
        if(!game || !result?.learning || result.outOfSync || !game.history?.file)return;
        const temporary=this.file+'.'+randomUUID()+'.tmp';
        try {
            if(this.game!==game){
                this.begin(game,{version:1,prior:game.history.original??null,events:[]});
            }
            const log=this.state;
            const skipped=game.intermediate??[];
            game.intermediate=null;
            const frame=JSON.stringify(input);
            if(!skipped.length && this.encodedEvents.at(-1)===frame && !this.failed)return;
            this.encodedEvents.push(...skipped.map(event=>JSON.stringify(event)),frame);
            log.items={...input.items};
            if(result.usedItem)log.items[result.usedItem]=false;
            log.steps=game.steps;
            if(this.windowed){
                log.mapFile=game.history.file;
                if(game.history.sharedHash===undefined)game.history.sharedHash=fileHash(log.mapFile);
                log.mapHash=game.history.sharedHash;
            }else log.mapHash=fileHash(game.history.file);
            const data=this.serialize();
            // UTF-8 uses at most three bytes per UTF-16 code unit.
            if(this.encodedEvents.length>1024 || (3*data.length>maxBytes && host('length',data)>maxBytes))
                throw Error('checkpoint limit');
            mkdirSync(this.folder,{recursive:true});
            writeFileSync(temporary,data,{flag:'wx'});
            renameSync(temporary,this.file);
            this.failed=false;
        } catch {
            this.failed=true;
            result.checkpointWarning='本局断点未保存，请保持小窗打开。';
            try {unlinkSync(temporary);}catch{}
        }
    }
}

