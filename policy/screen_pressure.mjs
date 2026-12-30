// Estimate the same removal pressure as a complete graph would give, using
// only visible positions and confirmed picks. Never add faces or blockers.
import * as original from './pressure_weights.mjs';
import * as ordinary from './ordinary_weights.mjs';

const stride=512, half=4;
const x=p=>p%stride, y=p=>Math.floor(p/stride);
const offsets=[];
for(let dy=-1;dy<=1;dy++)for(let dx=-1;dx<=1;dx++)
    offsets.push(half*(dx+stride*dy));

// The longest observed chain of overlapping picks is a lower bound on
// the number of layers already excavated. Rebuild it after undo as well.
function history(picks){
    const heights=new Map(),counts=new Map();
    for(const p of picks){
        let h=0;
        for(const d of offsets)h=Math.max(h,heights.get(p+d)??0);
        heights.set(p,h+1);
        counts.set(p,(counts.get(p)??0)+1);
    }
    return {counts,heights};
}

function components(all,visible,counts,heights){
    const groups=new Map();
    for(const s of all){
        if(groups.has(s))continue;
        const group={size:0,total:0,peak:0,shown:0};
        groups.set(s,group);
        const pending=[s];
        for(const a of pending){
            group.size++;
            group.total+=counts.get(a)??0;
            group.peak=Math.max(group.peak,heights.get(a)??0);
            if(visible.has(a))group.shown++;
            for(const d of offsets){
                const b=a+d;
                if(!groups.has(b)&&all.has(b)){
                    groups.set(b,group);
                    pending.push(b);
                }
            }
        }
    }
    return groups;
}

// Adjacent and diagonal neighbours can belong to separate piles even
// when they fall in the same ring. Distinguish the exposed surface from
// overlapping corners. This describes the picture, never a legal move.
const directions=[
    [-half,half,-stride*half,stride*half],
    [-(stride+1)*half,-(stride-1)*half,(stride-1)*half,(stride+1)*half]
];
function surfaceFields(rows,sites,visible,tops,counts,heights){
    const xs=Array.from(visible,x),ys=Array.from(visible,y);
    const left=Math.min(...xs),right=Math.max(...xs),top=Math.min(...ys),bottom=Math.max(...ys);
    for(let i=0;i<sites.length;i++){
        const s=sites[i];
        if(s==null)continue;
        const fields=rows[i];
        fields.push(+tops.has(s),tops.size,Math.min(x(s)-left,right-x(s)),Math.min(y(s)-top,bottom-y(s)));
        for(let scale=1;scale<=2;scale++)for(const group of directions){
            let shown=0,free=0,again=0,peak=0,taken=0;
            for(const offset of group){
                const a=s+offset*scale;
                const h=heights.get(a)??0;
                if(visible.has(a)){
                    shown++;
                    if(h)again++;
                }
                if(tops.has(a))free++;
                peak=Math.max(peak,h);
                taken+=counts.get(a)??0;
            }
            fields.push(shown,free,again,peak,taken);
        }
    }
}

// A null site is a reserve or blind stack. Indexing stays in frame order.
// The feature order here is shared with the offline geometry sampler.
export function measures(sites,picks,extended=false){
    const {counts,heights}=history(picks);
    const shown=sites.filter(s=>s!=null);
    const all=new Set([...counts.keys(),...shown]);
    const visible=new Set(shown),tops=extended?new Set():null;
    const groups=components(all,visible,counts,heights);
    const xs=Array.from(all,x),ys=Array.from(all,y);
    const left=Math.min(...xs),right=Math.max(...xs),top=Math.min(...ys),bottom=Math.max(...ys);
    const rows=sites.map((s,i)=>{
        if(s==null)return null;
        const {size,total,peak,shown:connected}=groups.get(s);
        const dx=Math.min(x(s)-left,right-x(s)),dy=Math.min(y(s)-top,bottom-y(s));
        const fields=[picks.length,shown.length,counts.get(s)??0,heights.get(s)??0,
            Math.log(1+size),Math.log(1+total),peak,connected,Math.min(dx,dy),Math.max(dx,dy),dx,dy];
        // Four concentric half-tile rings. Overlapping predecessors in
        // frame order describe the public surface, including visible corners.
        const seen=[0,0,0,0],prev=[0,0,0,0],distinct=[0,0,0,0];
        const max=[0,0,0,0],levels=[0,0,0,0],repeats=[0,0,0,0];
        let coverage=0,parents=0,covered=false;
        for(let j=0;j<sites.length;j++){
            const a=sites[j];
            if(a==null || i===j)continue;
            const distance=Math.max(Math.abs(x(a)-x(s)),Math.abs(y(a)-y(s)));
            if(j<i && distance<2*half)covered=true;
            const k=distance/half-1;
            if(!Number.isInteger(k) || k<0 || k>3)continue;
            if(k===0 && j<i)parents++;
            seen[k]++;
            repeats[k]+=Math.min(3,counts.get(a)??0);
        }
        for(let v=-4;v<=4;v++)for(let u=-4;u<=4;u++){
            const a=s+half*(u+stride*v),c=counts.get(a)??0;
            if(!c)continue;
            const k=Math.max(0,Math.abs(u)-1,Math.abs(v)-1);
            if(!k)coverage+=c*(u ? .5 : 1)*(v ? .5 : 1);
            prev[k]+=c;
            distinct[k]++;
            max[k]=Math.max(max[k],c);
            levels[k]=Math.max(levels[k],heights.get(a)??0);
        }
        if(tops && !covered)tops.add(s);
        return fields.concat([parents,coverage],seen,prev,distinct,max,levels,repeats);
    });
    if(tops)surfaceFields(rows,sites,visible,tops,counts,heights);
    return rows;
}

function layer(rows,values){
    return rows.map(row=>{
        let sum=row[values.length];
        for(let i=0;i<values.length;i++)sum+=row[i]*values[i];
        return Math.max(0,sum);
    });
}

let parameters;
function batchScores(sites,picks){
    const n=sites.length;
    if(typeof globalThis.surfaceScores!=='function' || !n || n>96 || picks.length>320)return null;
    // Keep all nonlinear functions in the same JS runtime as the fallback.
    // At most 96 visible and 320 previously taken sites can be connected.
    parameters??=new Float64Array([...ordinary.first.flat(),...ordinary.second.flat(),
        ...ordinary.output,ordinary.bias,...Array.from({length:417},(_,i)=>Math.log(1+i))]);
    const offset=parameters.length+2,data=new Float64Array(offset+n+picks.length);
    data.set(parameters);
    data[offset-2]=n;
    data[offset-1]=picks.length;
    for(let i=0;i<n;i++)data[offset+i]=sites[i]??-1;
    data.set(picks,offset+n);
    return globalThis.surfaceScores(data.buffer)===n ? data.subarray(offset,offset+n) : null;
}

export function surfacePressure(cards,site,picks,extended=false){
    const {first,second,output,bias}=extended?ordinary:original;
    const sites=cards.map(c=>c.reserve || c.blind ? null : site(c));
    const scores=extended && batchScores(sites,picks);
    const rows=scores ? null : measures(sites,picks,extended);
    return cards.map((c,i)=>{
        if(c.reserve)return 0;
        if(c.blind){
            const n=c.stack?.remaining??c.rim?.count;
            if(Number.isInteger(n) && n>=1 && n<=48)return 3.8*Math.sqrt(n-1);
            return extended?6:8;
        }
        let score=scores?scores[i]:bias;
        if(!scores){
            const values=layer(second,layer(first,rows[i]));
            for(let j=0;j<values.length;j++)score+=output[j]*values[j];
        }
        score=Math.max(0,Math.min(48,score));
        if(!extended)return score;
        // Leave likely loose tiles available as matches. Give the work
        // needed to open a tall stack more weight in the visible search.
        if(score<4)score-=3;
        return score*Math.pow(Math.max(.02,Math.abs(score)/15),.25);
    });
}
