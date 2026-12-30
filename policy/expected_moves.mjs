import {insert} from './screen_hint_session.mjs';
import {checkGap} from './snapshot_sequence.mjs';

const same=(a,b)=>a.length===b.length && a.every((v,i)=>v===b[i]);
const reserve=cards=>cards.filter(c=>c.reserve && !c.parents.length).map(c=>c.face).sort();

// Keep one plan per live session. References are to this verified view, never
// to the next scan's array indices. Unknown faces under a pick stay unknown.
export function expectedMoves(game,result,picks) {
    const {frame,round,session:s}=game;
    if(!frame || !result || result.outOfSync || result.awaitingMove || result.issue ||
       game.simulating || game.history?.pendingReveal!=null)return null;
    const {cards,tray}=frame.view;
    const items={...s.items};
    const item=result.item;
    if(item){
        let hand=tray, row=reserve(cards);
        if(item==='move_out' || item==='revive'){
            if(tray.length<3 || (tray.length===7)!==(item==='revive'))return null;
            hand=tray.slice(3);
            row=tray.slice(0,3).sort();
        }else if(item==='undo'){
            const restored=s.lastPick?.card;
            if(!restored)return null;
            if(game.beforePick){
                hand=game.beforePick.tray;
                row=reserve(game.beforePick.cards);
            }else{
                const i=tray.lastIndexOf(restored.face);
                if(i<0 || restored.reserve)return null;
                hand=tray.slice();
                hand.splice(i,1);
            }
        }else if(item!=='shuffle')return null;
        items[item]=0;
        return {view:frame.view,items,item,steps:[{tray:hand,reserve:row}]};
    }
    if(result.index==null || !s.observation)return null;
    const route=picks??[result.index];
    if(!route.length || route.length>6 || route[0]!==result.index)return null;
    const taken=game.matched ? new Set(round.taken) : null;
    const {v,index}=s.observation;
    const steps=[], path=[];
    let hand=tray, row=reserve(cards);
    for(const source of route){
        const i=frame.index.indexOf(source), card=cards[i];
        const target=v.cards[index.indexOf(i)];
        if(i<0 || !card || card.parents.length || !target?.ready || target.face!==card.face ||
           hand.length>=7 || path.some(p=>p.card===card))return null;
        path.push({card,id:target.id,index:i,tray:hand});
        hand=insert(hand,card.face);
        if(card.reserve){
            const column=s.columns.get(Math.round(card.x/s.pitch));
            row=reserve(cards.filter(c=>c!==card));
            if(column?.length>1){
                const below=column.at(-2);
                if(below)row.push(below.face);
                else row=null;
                row?.sort();
            }
        }else if(taken)taken.add(card.slot);
        // For an incomplete map the original view and the removed positions
        // constrain the surviving tops. project() checks new neighbours.
        steps.push({path:path.slice(),tray:hand,reserve:row,
            surface:taken ? round.surface(taken) : null});
    }
    const plan={view:frame.view,items,steps};
    if(picks){
        plan.start=game.steps;
        plan.offset=result.pickOffset??0;
    }
    return plan;
}

// A clean scan can arrive after any number of taps, including zero. Keep
// the unplayed part of the issued group tied to template slots. A new
// screenshot can reorder the cards and reveal new tiles between them.
export function remainingMoves(game,result){
    const {expected:plan,frame,round,session:s}=game;
    if(plan?.start==null || !frame || !game.matched || !s.mappedOrdinary ||
       result.usedItem || result.newOpening || result.issue || result.outOfSync ||
       result.awaitingMove || game.paid || game.history?.pendingReveal!=null ||
       s.world?.colors.known.size || Object.keys(plan.items).some(k=>!!plan.items[k]!==!!s.items[k]))
        return null;
    const count=game.steps-plan.start;
    if(count<0 || count>=plan.steps.length)return null;
    const {cards,tray}=frame.view;
    const path=plan.steps.at(-1).path;
    const hand=count ? plan.steps[count-1].tray : plan.view.tray;
    if(!same(hand,tray) || !same(reserve(plan.view.cards),reserve(cards)))return null;
    // Only committed removals count, even if a display-only estimate ran ahead.
    // This also covers a prefix independently verified by the fallback.
    if(!path.slice(0,count).every(p=>round.taken.has(p.card.slot)))return null;
    const picks=[];
    for(const {card} of path.slice(count)){
        const i=cards.findIndex(c=>!c.reserve && !c.parents.length && c.slot===card.slot);
        const c=cards[i], source=frame.index[i];
        if(!c || c.face!==card.face || c.blind || c.marked || c.gold!=null ||
           !Number.isInteger(source) || source<0)return null;
        picks.push(source);
    }
    return {picks,offset:plan.offset+count};
}

// Try the issued route before enumerating alternative moves. Never resolve
// ambiguous observations by assuming the player followed a recommendation.
export function matchExpected(game,input) {
    const plan=game.expected;
    if(!plan || plan.view!==game.frame?.view || input.victory || input.confirmPick!=null ||
       input.pendingShuffle || game.pendingRepeat || game.history?.pendingReveal!=null ||
       Math.abs(input.pitch-game.session.pitch)>4)return null;
    const {item,steps,items}=plan;
    if(input.spent?.length && (input.spent.length!==1 || input.spent[0]!==item))return null;
    if(Object.keys(items).some(k=>k!==item && !!items[k]!==!!input.items[k]))return null;
    const row=reserve(input.cards);
    let match=null;
    for(const step of steps){
        if(!same(step.tray,input.tray) || !step.reserve || !same(step.reserve,row))continue;
        const change=item ? game.expectedItem(input,item) :
            step.path.length===1 ? game.expectedPick(input,step) :
            checkGap(game,input,false,null,step);
        if(!change?.frame)continue;
        if(match)return null;
        match={...change,expectedSteps:step.path?.length??1};
    }
    return match;
}
