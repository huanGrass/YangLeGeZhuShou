// Geometry only. Each slot is [pixelX, pixelY, blind, higherOverlappingSlots].
// Even a stack that shifts by 1/8 tile has a distinct id for each occurrence.
export class TemplateRound {
    constructor(slots,pitch) {
        if (!Array.isArray(slots) || !slots.length || slots.length>2048 ||
            !slots.every((s,i)=>Array.isArray(s) && s.length===4 &&
                Number.isFinite(s[0]) && Number.isFinite(s[1]) && typeof s[2]==='boolean' &&
                Array.isArray(s[3]) && s[3].every(j=>Number.isInteger(j)&&j>=0&&j<i)))
            throw Error('invalid template geometry');
        this.slots=slots;
        this.pitch=pitch;
        this.prior={complete:true,nodes:slots.map((s,i)=>[i,...s[3]])};
        this.taken=new Set();
    }
    id(c) { return c.slot; }
    confirm(c) { this.taken.add(c.slot); }
    undo(c) {
        if (!this.taken.delete(c.slot)) throw Error('unexpected template undo');
    }
    // A bent stack can show stripes on both axes. Only a unique layer
    // exposed by this exact slot establishes the direction of one step.
    stackStep(slot,covered,taken) {
        const [x,y]=this.slots[slot];
        const next=covered.filter(j=>{
            const [u,v,blind,parents]=this.slots[j];
            return blind && Math.max(Math.abs(u-x),Math.abs(v-y))<this.pitch*.30 &&
                parents.includes(slot) && parents.every(p=>p===slot || taken.has(p));
        });
        if(next.length!==1)return null;
        const [u,v]=this.slots[next[0]];
        const dx=(u-x)/this.pitch, dy=(v-y)/this.pitch;
        const a=Math.round(dx*8), b=Math.round(dy*8);
        return Math.abs(a)+Math.abs(b)===1 && Math.max(Math.abs(dx-a/8),Math.abs(dy-b/8))<.025
            ? [a,b] : null;
    }
    surface(taken) {
        const bright=new Set(), covered=[];
        for (let i=0;i<this.slots.length;i++) {
            if (taken.has(i)) continue;
            if (this.slots[i][3].every(j=>taken.has(j))) bright.add(i);
            else covered.push(i);
        }
        return {bright,covered};
    }
    project(view,taken=this.taken,expected=null) {
        if (view.pitch!==this.pitch) return null;
        // Matching consumes a local set. A rejected frame may be followed by
        // a clearer observation of the same prefix.
        const {bright,covered}=expected ? {...expected,bright:new Set(expected.bright)} : this.surface(taken);
        const cards=[], index=[], remap=[], seen=new Set();
        for (const [i,c] of view.cards.entries()) {
            let card=c;
            if (!c.reserve) {
                const dark=c.parents.length>0;
                const parents=c.parents.map(p=>remap[p]);
                if (parents.includes(undefined)) continue;
                // Require every selectable top. A dubious corner can simply be
                // omitted, along with fragments whose only evidence relies on it.
                let slot, distance=this.pitch*(dark ? .09 : .14);
                for (const j of dark?covered:bright) {
                    const [x,y]=this.slots[j];
                    const d=Math.max(Math.abs(x-c.x),Math.abs(y-c.y));
                    if (d<distance) { slot=j; distance=d; }
                }
                if (slot===undefined || seen.has(slot)) {
                    if (dark) continue;
                    return null;
                }
                if (!dark) bright.delete(slot);
                seen.add(slot);
                card={...c,slot,blind:this.slots[slot][2],parents};
                // Covered neighbours can look like stripes beside a normal
                // tile. Only a mapped stack can require a sliding replacement.
                // Keep the raw observation intact for checkpoint replay.
                if (!card.blind && (card.rim || card.stack)) {
                    delete card.rim;
                    delete card.stack;
                } else if (!dark && card.blind) {
                    const step=this.stackStep(slot,covered,taken);
                    if(step)card.mappedStep=step;
                    // Keep the original measurements in the raw observation.
                    if(card.rim?.dx && step?.[0]===card.rim.dx &&
                       card.stack?.path?.[1]?.[1] && !card.stack.bolts?.length)delete card.stack;
                }
            }
            remap[i]=cards.length;
            cards.push(card);
            index.push(i);
        }
        return bright.size ? null : {view:{cards,tray:view.tray},index};
    }
}
