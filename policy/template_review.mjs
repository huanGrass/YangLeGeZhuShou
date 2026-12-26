// Compare visible first picks on the same possible continuations.
// A template carries geometry only. Never pass frame pixels, cloud IDs,
// unobserved faces or the locations of covered lightning timers.
const layouts=new WeakMap(), recent=new WeakMap();
// Layout and word offsets mirror native/mapped/engine.hpp. The state holds
// up to six reserve entries after the board, regardless of its size.
const maxSlots=320, header=64, present=256, rotating=512, selectable=1024;
// Give items separate codes. A reserve card may already have a negative ID.
const items=['revive','move_out','undo','shuffle'], itemBase=-101;

function geometry(slots,pitch){
    const cached=layouts.get(slots);
    if(cached?.pitch===pitch)return cached.data;
    const [x,y]=slots[0],words=[slots.length];
    for(const [u,v,blind,above] of slots){
        words.push(Math.round((u-x)*8/pitch),Math.round((v-y)*8/pitch),
            Number(blind),above.length,...above);
    }
    const data=new Int32Array(words);
    layouts.set(slots,{pitch,data});
    return data;
}

// A column key is an absolute screen position in tile widths. Remember
// all three even when a later capture shows only one surviving stack.
export function rememberColumns(session){
    if(session.columns.size===3)
        session.reserveOrder=[...session.columns.keys()].sort((a,b)=>a-b);
}

export function review(session,v,pick){
    const solver=globalThis.templatePick;
    if(typeof solver!=='function'||session.replayingPick||session.legacyBatch||
       pick==null||pick==='revive'||v.tray.length>=7)return pick;
    const paid=session.remaining?.template;
    const lightning=session.activeGold && session.complete && !!session.round.slots;
    if(!session.mappedOrdinary&&!session.mappedColor&&!lightning&&!paid)return pick;
    const slots=paid?session.remaining.layout:session.round.slots;
    const active=paid?session.remaining.total-session.cleared:v.active;
    if(!slots||slots.length>maxSlots||active<18||active>285)return pick;
    if(!session.mappedOrdinary && active>213)return pick;
    const compareItems=!lightning&&!v.items.revive&&v.items.shuffle&&v.tray.length>=4;
    if(typeof pick!=='number'&&(!compareItems||!items.includes(pick)))return pick;

    const m=session.base.memory,state=new Int32Array(header+maxSlots+6);
    state[0]=session.mappedColor?1:paid||lightning?2:0;
    state[57]=v.collected??0;
    state[1]=active;
    state[3]=Number(!!paid);
    for(let k=0;k<items.length;k++)if(v.items[items[k]])state[4]|=1<<k;
    state[5]=v.tray.length;
    state.set(v.tray,10);
    state[17]=session.lastPick?.card?.face??0;
    state.set(session.totals,18);
    for(let i=0;i<slots.length;i++)if(m.live[i])state[header+i]=present;
    if(session.mappedColor){
        const colors=session.world.colors;
        state.set(colors.taken,36);
        state[58]=colors.shown;
        for(const k of colors.known)if(!colors.fixed.has(k))state[header+k]|=rotating;
    }

    const previous=session.lastPick?.card;
    const priorColumn=previous?.reserve?Math.round(previous.x/session.pitch):null;
    const columns=session.reserveOrder??[...new Set([...session.columns.keys(),
        ...(priorColumn===null?[]:[priorColumn])])].sort((a,b)=>a-b);
    const reserve=new Map();
    for(const [key,list] of session.columns){
        const col=columns.indexOf(key);
        if(col<0||col>2||list.length>2)return pick;
        state[54+col]=list.length;
        for(let j=0;j<list.length;j++){
            if(!list[j])return pick;
            reserve.set(list[j].id,maxSlots+2*col+j);
        }
    }
    const idOf=a=>a==null?-1:reserve.get(a)??m.slots.get(a)??-1;
    const targets=new Map();
    for(const c of v.cards){
        if(c.forecast)continue;
        const i=idOf(c.id);
        if(i<0||i>=maxSlots+6||(i<maxSlots&&!(state[header+i]&present))){
            if(c.face)return pick;
            continue;
        }
        if(c.ready&&!c.face)return pick;
        if(state[header+i]&31)return pick;
        state[header+i]|=c.face|(c.ready?selectable:0);
        if(lightning&&c.ready&&c.face===17&&c.gold>0)
            state[header+i]|=Math.min(4,c.gold)<<12;
        if(c.ready)targets.set(i,c);
    }
    // An undo can cover a previously seen face and its blocker. Preserve
    // that observation for sampling only. The session drops stale faces
    // on a shuffle or redraw. After payout the same ID may be reused.
    if(!paid)for(const [id,card] of session.faces){
        const i=m.slots.get(id);
        if(i===undefined||i<0||i>=slots.length)continue;
        const flags=state[header+i];
        if((flags&present)&&!(flags&31))state[header+i]|=card.face;
    }
    state[6]=typeof pick==='number'?idOf(pick):itemBase-items.indexOf(pick);
    if(typeof pick==='number'&&!targets.has(state[6]))return pick;
    state[7]=idOf(v.undo);
    if(v.undo!=null){
        if(previous?.reserve){
            const col=columns.indexOf(priorColumn);
            state[7]=col<0||col>2?-1:maxSlots+2*col+state[54+col];
        }else if(paid){
            // After payout the next occurrence may reuse the screen ID.
            state[7]=session.remaining.pickedSlot??-1;
        }
    }
    state[8]=idOf(v.lastUndo);

    const layout=geometry(slots,session.pitch),last=recent.get(session);
    const same=last?.layout===layout&&state.every((value,i)=>value===last.state[i]);
    const choice=same?last.choice:solver(layout.buffer,state.buffer);
    if(!same)recent.set(session,{layout,state,choice});
    if(compareItems&&choice<itemBase){
        const item=items[itemBase-choice];
        if(item==='undo'&&(v.undo==null||state[7]<0))return pick;
        return item&&v.items[item]?item:pick;
    }
    if(choice===state[6]||!targets.has(choice))return pick;
    const c=targets.get(choice);
    if(c.id===v.lastUndo)return pick;
    if(v.tray.length===6&&!v.items.revive&&v.tray.filter(f=>f===c.face).length!==2)return pick;
    return c.id;
}
