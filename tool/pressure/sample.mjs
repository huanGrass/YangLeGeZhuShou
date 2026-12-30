// Generate training examples from top-to-bottom lists of tile centres,
// measured in eighths of a tile. No deal, symbol, outcome or map ID is used.
import {readFileSync,writeFileSync} from 'node:fs';
import {measures} from '../../policy/screen_pressure.mjs';

let seed=2049;
function random(){
    seed=(seed+0x6D2B79F5)|0;
    let n=Math.imul(seed^(seed>>>15),1|seed);
    n^=n+Math.imul(n^(n>>>7),61|n);
    return ((n^(n>>>14))>>>0)/4294967296;
}

function geometry(points){
    const parents=[],corners=[],ancestors=[];
    for(const [i,[x,y]] of points.entries()){
        const above=[],cover=[[],[],[],[]];
        for(let j=0;j<i;j++){
            const dx=points[j][0]-x,dy=points[j][1]-y;
            if(Math.abs(dx)>=8 || Math.abs(dy)>=8)continue;
            above.push(j);
            for(let q=0;q<4;q++){
                if(Math.abs(dx-(q&1?2:-2))<4 && Math.abs(dy-(q&2?2:-2))<4)cover[q].push(j);
            }
        }
        const indirect=new Set(above.flatMap(j=>ancestors[j]));
        parents.push(above.filter(j=>!indirect.has(j)));
        ancestors.push([...new Set([...indirect,...above])]);
        corners.push(cover);
    }
    const work=points.map(()=>0);
    for(const group of ancestors)for(const j of group)work[j]++;
    const rank=work.map(n=>2*Math.sqrt(n));
    const sites=points.map(([x,y])=>128+x+512*(128+y));
    return {sites,parents,corners,rank,ancestors};
}

function sample({sites,parents,corners,rank},out){
    // Vary the preference for deep stacks to get a mix of excavation orders.
    for(let t=0;t<64;t++){
        const live=sites.map(()=>true),picks=[];
        const strength=random()*3;
        for(let step=0;step<sites.length;step++){
            const free=[];
            for(let i=0;i<sites.length;i++)if(live[i]&&!parents[i].some(p=>live[p]))free.push(i);
            if(random()<.09){
                const visible=free.concat(sites.flatMap((_,i)=>live[i]&&!free.includes(i)&&
                    corners[i].some(cover=>!cover.some(p=>live[p]))?[i]:[]));
                const data=measures(visible.map(i=>sites[i]),picks);
                // Rotate one quarter of the samples. Only the separate
                // horizontal and vertical distances change under rotation.
                if(t%4===3)for(const row of data)[row[10],row[11]]=[row[11],row[10]];
                const mass=sites.map(()=>1),height=sites.map(()=>0),opens=sites.map(()=>0);
                for(let j=sites.length-1;j>=0;j--)if(live[j]){
                    const ps=parents[j].filter(p=>live[p]);
                    for(const p of ps){
                        mass[p]+=mass[j]/ps.length;
                        height[p]=Math.max(height[p],1+height[j]);
                        if(ps.length===1)opens[p]++;
                    }
                }
                // Complete-map pressure including SupplyPolicy's work term.
                visible.forEach((i,j)=>out.push(...data[j],
                    rank[i]+Math.sqrt(mass[i]-1)+.2*height[i]+.9*opens[i]));
            }
            let best=-1,chosen;
            for(const i of free){
                const value=random()*(1+rank[i])**strength;
                if(value>best){best=value;chosen=i;}
            }
            live[chosen]=false;
            picks.push(sites[chosen]);
        }
    }
}

const [output,...inputs]=process.argv.slice(2);
if(inputs.length){
    const {sampleOrdinary}=await import('./sample_ordinary.mjs');
    seed=4098370728;
    sampleOrdinary(output,inputs,geometry,random);
}else{
    const layouts=JSON.parse(readFileSync(new URL('./layouts.json',import.meta.url)));
    const out=[];
    for(const points of layouts)sample(geometry(points),out);
    writeFileSync(output,Buffer.from(new Float32Array(out).buffer));
}
