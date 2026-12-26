// Estimate the same removal pressure as a complete graph would give, using
// only visible positions and confirmed picks. Never add faces or blockers.
import {first,second,output,bias} from './pressure_weights.mjs';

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

// A null site is a reserve or blind stack. Indexing stays in frame order.
// The feature order here is shared with the offline geometry sampler.
export function measures(sites,picks){
    const {counts,heights}=history(picks);
    const shown=sites.filter(s=>s!=null);
    const all=new Set([...counts.keys(),...shown]);
    const groups=components(all,new Set(shown),counts,heights);
    const xs=Array.from(all,x),ys=Array.from(all,y);
    const left=Math.min(...xs),right=Math.max(...xs),top=Math.min(...ys),bottom=Math.max(...ys);
    return sites.map((s,i)=>{
        if(s==null)return null;
        const {size,total,peak,shown:connected}=groups.get(s);
        const dx=Math.min(x(s)-left,right-x(s)),dy=Math.min(y(s)-top,bottom-y(s));
        const fields=[picks.length,shown.length,counts.get(s)??0,heights.get(s)??0,
            Math.log(1+size),Math.log(1+total),peak,connected,Math.min(dx,dy),Math.max(dx,dy),dx,dy];
        // Four concentric half-tile rings. Overlapping predecessors in
        // frame order describe the public surface, including visible corners.
        const seen=[0,0,0,0],prev=[0,0,0,0],distinct=[0,0,0,0];
        const max=[0,0,0,0],levels=[0,0,0,0],repeats=[0,0,0,0];
        let coverage=0,parents=0;
        for(let j=0;j<sites.length;j++){
            const a=sites[j];
            if(a==null || i===j)continue;
            const k=Math.max(Math.abs(x(a)-x(s)),Math.abs(y(a)-y(s)))/half-1;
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
        return fields.concat([parents,coverage],seen,prev,distinct,max,levels,repeats);
    });
}

function layer(rows,values){
    return rows.map(row=>{
        let sum=row[values.length];
        for(let i=0;i<values.length;i++)sum+=row[i]*values[i];
        return Math.max(0,sum);
    });
}

export function surfacePressure(cards,site,picks){
    const sites=cards.map(c=>c.reserve || c.blind ? null : site(c));
    return measures(sites,picks).map((fields,i)=>{
        const c=cards[i];
        if(c.reserve)return 0;
        if(c.blind){
            const n=c.stack?.remaining??c.rim?.count;
            return Number.isInteger(n) && n>=1 && n<=48 ? 3.8*Math.sqrt(n-1) : 8;
        }
        const values=layer(second,layer(first,fields));
        let score=bias;
        for(let j=0;j<values.length;j++)score+=output[j]*values[j];
        return Math.max(0,Math.min(48,score));
    });
}
