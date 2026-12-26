import {ScreenSession} from './screen_session.mjs';
import {surfacePressure} from './screen_pressure.mjs';

// Legacy multi-pick checkpoints reconstruct the old offer by replaying
// its original ranking. Keep that ranking confined to batch replay.
// ScreenRound.site uses a 512-wide lattice with 8 units per tile.
const stride=512, half=4;
function openingBonus(round,cards) {
    const sites=cards.map(c=>c.reserve?null:round.site(c));
    return cards.map((c,i)=>{
        if (c.reserve) return 0;
        if (c.blind) return 8;
        const site=sites[i], x=site%stride, y=Math.floor(site/stride);
        let neighbors=0, overlaps=0, visited=0;
        for (let j=0;j<sites.length;j++) {
            if (i===j || sites[j]===null || cards[j].blind) continue;
            const dx=Math.abs(x-sites[j]%stride), dy=Math.abs(y-Math.floor(sites[j]/stride));
            const distance=Math.max(dx,dy);
            if (distance<=2*half) neighbors++;
            if (distance<2*half) overlaps++;
        }
        // counts tracks confirmed board picks and is rolled back on undo.
        for (let dy=-1;dy<=1;dy++) for (let dx=-1;dx<=1;dx++)
            if (round.counts.get(site+half*(dx+stride*dy))) visited++;
        return neighbors+2*visited-3*Math.sqrt(round.counts.get(site)??0)+overlaps;
    });
}

export class OpeningSession extends ScreenSession {
    observe(view) {
        const observation=super.observe(view);
        const r=this.round;
        this.estimateDepth=!!r.site && !r.prior && !this.legacyBatch;
        if (!r.site || r.prior) return observation;
        if (this.estimateDepth) {
            // Keep inferred layers out of the observation. The solver may
            // modify each score vector, so reuse only the underlying estimate.
            const {index}=observation;
            let values;
            this.base.memory.pressure=()=>{
                values??=surfacePressure(view.cards,r.site,r.picks.map(id=>Math.floor(id/stride)));
                return index.map(j=>j<0?0:values[j]);
            };
            return observation;
        }
        const memory=this.base.memory;
        const pressure=memory.pressure;
        // The planner still gets exactly the visible paths and target indices
        // supplied by ScreenSession. No estimated position is added to a path.
        memory.pressure=()=>{
            const scores=pressure();
            const extra=openingBonus(this.round,view.cards);
            for (let i=0;i<extra.length;i++) scores[i]+=extra[i];
            return scores;
        };
        return observation;
    }
}
