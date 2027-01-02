// A learned layout or an older checkpoint may lack the cloud target.
// Keep the actual collection count intact, including during a delayed payout.
export const defaultGoal=10;
export const boltsNeeded=view=>(view.lightningGoal??defaultGoal)-view.collected;

// Both a triple and an immediate payout resolve before the seventh-slot check.
// Use the observed timer, never a forecast, a reserve copy or a spent bolt.
export function fillsTray(tray,card,collected,goal=defaultGoal){
    if(tray.length!==6 || tray.filter(f=>f===card.face).length===2)return false;
    return !(goal-collected===1 && card.face===17 && !card.reserve && !card.forecast &&
        Number.isInteger(card.gold) && card.gold>=1 && card.gold<=4);
}

// A setup pick may be rejected by tray safety or replaced by an item.
// Recheck the observed board after those reviews, before pausing the hint.
export function immediateReward(view,action,rewardStart=null) {
    if(boltsNeeded(view)!==1 || view.tray.length>=7)return null;
    let bolt=null;
    for(const c of view.cards){
        if(!c.ready || c.reserve || c.forecast || c.face!==17 || c.id===view.lastUndo ||
           !Number.isInteger(c.gold) || c.gold<1 || c.gold>4)continue;
        if(c.id===action)return null;
        if(!bolt || c.gold<bolt.gold)bolt=c;
    }
    if(!bolt)return null;
    // A route to another live bolt can outlast the first timer. It only
    // applies if the reviewed pick still starts that route.
    if(typeof action==='number' && (bolt.gold>1 || action===rewardStart)){
        const next=view.cards.find(c=>c.id===action && c.ready);
        if(next && (view.tray.length<6 || view.tray.filter(f=>f===next.face).length===2))
            return null;
    }
    return bolt.id;
}
