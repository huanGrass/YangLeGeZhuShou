import {TemplateRound} from './screen_template.mjs';
import {hasLightningEdge} from './screen_gold_memory.mjs';

// Both platforms normalize screenshots around the tray. Fit a single scale
// and translation to the entire playable surface, independent of face IDs,
// crop, DPI and the order in which the recognizer returned the cards.
function center(points) {
    const x=points.reduce((s,p)=>s+p[0],0)/points.length;
    const y=points.reduce((s,p)=>s+p[1],0)/points.length;
    const spread=points.reduce((s,p)=>s+(p[0]-x)**2+(p[1]-y)**2,0);
    return {x,y,spread};
}

function fit(map,view,visible) {
    const {layout,mode,colors}=map;
    const tops=layout.filter(p=>!p[3].length);
    if(tops.length!==visible.length || visible.length<2)return null;
    const src=center(tops), dst=center(visible.map(c=>[c.x,c.y]));
    const unit=Math.sqrt(dst.spread/src.spread);
    if(!Number.isFinite(unit) || Math.abs(8*unit-view.pitch)>.04*view.pitch)return null;
    const slots=layout.map(([x,y,blind,parents])=>
        [dst.x+(x-src.x)*unit,dst.y+(y-src.y)*unit,blind,parents]);
    const round=new TemplateRound(slots,view.pitch);
    // project requires exactly one observed top at every predicted site.
    const frame=round.project(view);
    if(!frame || frame.view.cards.some(c=>!c.parents.length &&
        ((c.marked && !colors.includes(c.slot)) ||
         ((c.face===17 || hasLightningEdge(c)) && mode!=='gold'))))
        return null;
    return round;
}

export function attachCloud(history,view) {
    if(view.tray.length || view.cards.some(c=>c.reserve) || view.spent?.length)return false;
    const maps=host('cloud','');
    if(!maps)return false;
    const visible=view.cards.filter(c=>!c.parents.length);
    let match;
    for(const kind of ['daily','world']){
        const map=maps[kind];
        const round=fit(map,view,visible);
        if(!round)continue;
        if(match)return false;
        match={kind,round,map};
    }
    if(!match)return false;
    const {kind,round,map}=match;
    // A checkpoint can resume this exact template. Never replace the
    // independently learned manual-v1 file with a downloaded layout.
    history.original={version:1,rounds:1,anchor:history.anchor,layout:round.slots,
        world:{colors:map.colors},cloud:{kind,date:maps.date,mode:map.mode}};
    history.round=round;
    history.known=round.slots.length;
    history.covered=0;
    history.prior=1;
    return true;
}
