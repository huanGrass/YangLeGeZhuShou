// A complete frame on a selectable tile is direct evidence. A change at a
// surviving occurrence after a triple is the fallback for missing frames.
// Deal-specific faces and remaining quotas never go into history.
const standard=[1,2,3,4,5,6,7,8];
const maxColors=3*standard.length;
const slot=c=>c.id-1;

function hit(n,copies,draws) {
    if(!copies || !draws)return 0;
    if(draws>n-copies)return 1;
    let miss=1;
    for(let i=0;i<copies;i++)miss*=(n-draws-i)/(n-i);
    return 1-miss;
}

// Linearity of expectation, with at most three rotating copies per face.
function clears(faces,n,draws,bag,fixed) {
    let value=0;
    for(const f of faces){
        const copies=bag[f],need=3-fixed[f]%3;
        value+=Math.floor(fixed[f]/3);
        if(need>copies || need>draws)continue;
        if(need===1)value+=hit(n,copies,draws);
        else{
            const pair=draws*(draws-1)/(n*(n-1));
            const triple=copies<3 || draws<3 ? 0 : pair*(draws-2)/(n-2);
            value+=need===3 ? triple : copies===2 ? pair : 3*pair-2*triple;
        }
    }
    return value;
}

// A single [3,3] quota means that one symbol lives entirely on rotating
// slots. Its screen number is unknown until we have seen either the full
// regular palette or every rotating symbol and just one is missing from
// the regular palette. A picked, returned or stored copy is still frozen.
function exclusiveSymbol(quotas,seen,regular,kinds){
    if(quotas?.length!==16)return 0;
    let rotating=0,exclusive=0;
    for(const [all,marked] of quotas){
        if(!marked)continue;
        if(marked!==3)return 0;
        rotating++;
        if(marked===all)exclusive++;
    }
    if(exclusive!==1)return 0;
    let count=0,face=0;
    for(let f=1;f<=16;f++)if(seen&(1<<f)){
        count++;
        if(regular[f])continue;
        if(face)return 0;
        face=f;
    }
    return count<=rotating && (kinds===15 || count===rotating) ? face : 0;
}

export class ColorPlan {
    constructor(known=[],fromCloud=false) {
        this.known=new Set(known);
        this.fixed=new Set();
        // Only a matched cloud layout certifies a shorter list. A local
        // record of 21 positions may still be missing the last triple.
        const n=this.known.size;
        this.total=fromCloud && n>0 && n<=maxColors && n%3===0 ? n : maxColors;
        this.remaining=this.total;
        this.shown=0;
        this.taken=new Uint8Array(18);
        this.markedFaces=new Set();
        this.setFaces();
        this.visible=new Map();
        this.previous=null;
    }
    get complete(){
        return this.known.size===this.total;
    }
    setFaces(faces=this.total===maxColors ? standard : []){
        // The still-image reader numbers symbols in order of discovery.
        // The fixed library uses the canonical order instead.
        this.faces=new Set(faces.filter(f=>Number.isInteger(f) && f>0 && f<=16));
        for(const f of this.markedFaces)this.faces.add(f);
    }
    rotating(c){
        return !c.reserve && this.known.has(slot(c)) && !this.fixed.has(slot(c));
    }
    canChange(a,b){
        return this.faces.has(a) && this.faces.has(b);
    }
    observe(raw,{v,index}){
        let changed=false;
        const visible=new Map();
        const marked=new Set();
        const counts=new Uint8Array(this.taken);
        for(const [i,c] of v.cards.entries()){
            if(c.reserve || index[i]<0)continue;
            const face=raw.cards[index[i]].face;
            if(!face)continue;
            const key=slot(c);
            visible.set(key,face);
            if(this.rotating(c)){
                counts[face]++;
                // A redraw can hide every copy of a previously observed
                // symbol. Remember its membership, never its old position.
                if(this.complete && face<=16)this.shown|=1<<face;
            }
            if(c.ready && raw.cards[index[i]].marked===true && face<=16 && !this.fixed.has(key))
                marked.add(key);
        }
        for(const key of marked){
            const face=visible.get(key);
            if(!this.known.has(key)){
                if(this.known.size>=this.total || counts[face]>=3)continue;
                this.known.add(key);
                counts[face]++;
            }
            this.markedFaces.add(face);
            this.faces.add(face);
        }
        if(this.previous){
            // Reject contradictory observations instead of learning more than
            // three copies, or treating the replacement under a pick as new evidence.
            for(const [key,face] of visible){
                const old=this.previous.get(key);
                if(!old || old===face || !this.canChange(old,face) || this.fixed.has(key))continue;
                if(this.known.has(key)){changed=true;continue;}
                if(this.known.size<this.total && counts[face]<3){
                    this.known.add(key);
                    counts[face]++;
                    changed=true;
                }
            }
        }
        this.visible=visible;
        this.previous=null;
        return changed;
    }
    record(player,{v,a}){
        this.previous=null;
        if(typeof a!=='number')return;
        const card=v.cards.find(c=>c.id===a);
        if(this.rotating(card)){
            // A returned tile is already frozen, including after an undo.
            this.fixed.add(slot(card));
            this.remaining--;
            this.taken[card.face]++;
        }
        if(v.tray.filter(f=>f===card.face).length!==2)return;
        this.previous=new Map(this.visible);
        this.previous.delete(slot(card));
        for(const key of this.known)if(!this.fixed.has(key)){
            player.faces.delete(key+1);
            player.confirmed.delete(key);
        }
    }
    // A symbol seen only on rotating tiles can disappear on the next
    // clear. Try to take it while there are still redraws to find its
    // partners. Subtract every frozen copy, including returns and reserve
    // tiles, before counting distinct regular symbols.
    rotatingPriority(v,cleared,supply,memory){
        if(!this.complete || this.remaining<2)return null;
        const regular=new Int16Array(cleared);
        const held=new Uint8Array(18),ready=new Uint8Array(18);
        let seen=this.shown,open=0;
        for(const f of v.tray){regular[f]++;held[f]++;}
        for(const c of v.cards){
            if(!c.face)continue;
            if(c.ready)ready[c.face]++;
            if(this.rotating(c)){
                seen|=1<<c.face;
                if(c.ready)open++;
            }else regular[c.face]++;
        }
        let kinds=0;
        for(let f=1;f<=16;f++){
            regular[f]-=this.taken[f];
            if(regular[f]<0)return null;
            if(regular[f])kinds++;
            if(this.taken[f])seen|=1<<f;
        }
        if(supply && memory && v.active>=15){
            const f=exclusiveSymbol(supply.quotas,seen,regular,kinds);
            if(f)return this.exclusivePriority(v,memory,f,held[f],ready[f],open);
        }
        if(kinds!==15 || this.remaining<=3)return null;
        const priority=[];
        for(const [i,c] of v.cards.entries()){
            const f=c.face;
            if(!f || regular[f] || held[f]===2 || !this.rotating(c))continue;
            const need=3-held[f];
            if(ready[f]>=need && v.tray.length+need<=7)continue;
            priority[i]=22;
        }
        return priority.length ? priority : null;
    }
    // Once the exclusive symbol is identified, keep several redraw sites
    // open. Give its current blockers more weight while the face is still
    // visible. This only affects ranking, never a claim of a known clear.
    exclusivePriority(v,{shape,live,slots},f,held,ready,open){
        if(this.taken[f]===3)return null;
        const waiting=new Set(),covers=new Uint16Array(live.length);
        for(const c of v.cards)if(c.face===f && this.rotating(c) && !c.ready)
            waiting.add(slots.get(c.id));
        for(let i=0;i<live.length;i++)if(live[i])
            for(const j of shape.below[i])covers[j]++;
        const reachable=held+ready>=3 && v.tray.length+3-held<=7;
        const take=held===2 || reachable ? 0 : this.taken[f] ? 150 : 105;
        const wait=open>5 ? 0 : (held?6:5)*Math.min(1,Math.max(0,(v.active-32)/77));
        const priority=[];
        for(const [i,c] of v.cards.entries()){
            if(c.reserve)continue;
            const k=slots.get(c.id);
            let score=0;
            if(live[k])for(const j of shape.below[k]){
                if(!live[j] || !this.known.has(j) || this.fixed.has(j))continue;
                score+=waiting.has(j) ? (this.taken[f]?24:12)/Math.pow(covers[j],1.1) :
                    3/Math.pow(covers[j]+.3,1.45);
            }
            score=Math.fround(score);
            if(this.rotating(c))score+=c.face!==f ? -wait : c.ready ? take : 0;
            if(score)priority[i]=score;
        }
        return priority.length ? priority : null;
    }
    adjust(v,depth){
        const n=this.remaining;
        if(n<2 || !this.faces.size || this.faces.size>this.total/3)return depth;
        const left=new Uint8Array(18),held=new Uint8Array(18);
        const fixed=new Uint8Array(18),showing=new Uint8Array(18);
        for(const f of this.faces)left[f]=Math.max(0,3-this.taken[f]);
        for(const f of v.tray){held[f]++;fixed[f]++;}
        let open=0;
        const children=new Map();
        for(const c of v.cards){
            if(c.ready){
                if(this.rotating(c)){
                    if(++showing[c.face]>left[c.face])return depth;
                    open++;
                }else fixed[c.face]++;
            }else if(!c.reserve && c.parents.length===1){
                const p=c.parents[0];
                if(!children.has(p))children.set(p,[]);
                children.get(p).push(c);
            }
        }
        const expected=clears(this.faces,n,open,left,fixed);
        for(const [i,c] of v.cards.entries()){
            if(!c.ready)continue;
            const rotating=this.rotating(c),f=c.face;
            const bag=left.slice(),after=fixed.slice();
            let draws=open-Number(rotating);
            if(rotating){bag[f]--;after[f]++;}
            // Only visible edges enter the forecast. A projected position
            // from the estimated graph can never supply a matching face.
            for(const child of children.get(c.id)??[]){
                if(this.rotating(child))draws++;
                else if(child.face)after[child.face]++;
            }
            const projected=clears(this.faces,n-Number(rotating),draws,bag,after);
            depth[i]+=4*(projected-expected);
            if(rotating && fixed[f]%3===2 && 7-v.tray.length>=3-held[f] && showing[f]===1)
                depth[i]+=5*(1-hit(n,left[f],open))*(held[f]?1:.6);
        }
        return depth;
    }
}
