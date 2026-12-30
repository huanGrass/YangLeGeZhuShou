// Independent of game faces, supply and deal. The inputs only contain
// centres in eighths of a tile and the blind-stack flag, top to bottom.
import {closeSync,openSync,readFileSync,writeSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {measures} from '../../policy/screen_pressure.mjs';

function simulate(points,geometry,random,write){
    const {sites,parents,corners,ancestors}=geometry(points);
    const order=points.map((_,i)=>i).sort((i,j)=>
        points[i][1]-points[j][1] || points[i][0]-points[j][0]);
    const children=points.map(()=>[]),work=points.map(()=>0),height=work.slice();
    for(const [i,ps] of parents.entries()){
        for(const p of ps)children[p].push(i);
        for(const p of ancestors[i])work[p]++;
    }
    for(let i=sites.length-1;i>=0;i--)
        for(const j of children[i])height[i]=Math.max(height[i],1+height[j]);
    const live=work.slice(),picks=[],tops=[];
    function observe(){
        // Covered corners only count if they can be linked to a visible
        // predecessor. The complete graph supplies targets, never features.
        const shown=tops.filter(i=>!points[i][2]),seen=new Set(tops);
        for(let i=0;i<sites.length;i++){
            if(!live[i] || seen.has(i) || points[i][2])continue;
            const [x,y]=points[i];
            if(corners[i].some(q=>!q.some(p=>live[p])) &&
                ancestors[i].some(p=>seen.has(p) && Math.abs(points[p][0]-x)<8 && Math.abs(points[p][1]-y)<8)){
                seen.add(i);
                shown.push(i);
            }
        }
        const mass=sites.map(()=>1),opens=sites.map(()=>0);
        for(let i=sites.length-1;i>=0;i--)if(live[i]){
            const active=parents[i].filter(p=>live[p]);
            for(const p of active){
                mass[p]+=mass[i]/active.length;
                if(active.length===1)opens[p]++;
            }
        }
        const fields=measures(shown.map(i=>sites[i]),picks,true);
        shown.forEach((i,j)=>write(fields[j],Math.sqrt(mass[i]-1)+.2*height[i]+
            .9*opens[i]+2*Math.sqrt(work[i]),+parents[i].some(p=>live[p])));
    }

    // Simulate legal pick orders biased towards tall piles, corners, or
    // loose tiles. Reserve the first 12 trajectories of each layout.
    for(let t=0;t<116;t++){
        live.fill(true);
        picks.length=tops.length=0;
        for(const i of order)if(!parents[i].length)tops.push(i);
        const ax=random()*2-1,ay=random()*2-1;
        const strength=t%5===0 ? random()*.8 : random()*2.1+.85;
        const tilt=t%3===0 ? 0 : random()*1.6;
        const cost=t%2===0 ? random()*1.6 : 0;
        const bias=points.map(([x,y,blind],i)=>{
            const direction=((x>28 ? ax : -ax)+(y>32 ? ay : -ay))*(blind ? .5 : 1);
            return (1+2*Math.sqrt(work[i])+.2*height[i])**strength*
                Math.exp(tilt*direction-(work[i]?0:cost));
        });
        for(let step=0;step<sites.length;step++){
            const sampled=(step===0 && t%4===0) || random()<.108;
            if(sampled && t>=12)observe();
            let best=-1,chosen;
            for(const [j,i] of tops.entries()){
                const value=bias[i]/-Math.log(1-Math.max(1e-9,random()));
                if(value>best){best=value;chosen=j;}
            }
            const [pick]=tops.splice(chosen,1);
            picks.push(sites[pick]);
            live[pick]=false;
            for(const j of children[pick])if(!parents[j].some(p=>live[p]))tops.push(j);
        }
    }
}

export function sampleOrdinary(output,inputs,geometry,random){
    const maps={};
    for(const file of inputs)for(const [key,slots] of Object.entries(JSON.parse(readFileSync(file)))){
        if(!/^\d+$/.test(key)||Object.hasOwn(maps,key)||!Array.isArray(slots)||!slots.length)
            throw Error('Invalid or duplicate layout '+key);
        maps[key]=slots.map(([x,y,,kind])=>{
            if(!Number.isInteger(x)||!Number.isInteger(y)||Math.max(Math.abs(x),Math.abs(y))>120||
                ![1,2,3].includes(kind))throw Error('Invalid slot in layout '+key);
            return [x,y,kind===2];
        });
    }
    const layouts=Object.values(maps);
    console.log('Geometry SHA256',createHash('sha256').update(JSON.stringify(layouts)).digest('hex'));
    const file=openSync(output,'wx');
    const batch=new Float32Array(64*16384);
    let at=0;
    function flush(){
        const buffer=new Uint8Array(batch.buffer,0,at*4);
        for(let p=0;p<buffer.length;)p+=writeSync(file,buffer,p,buffer.length-p);
        at=0;
    }
    function row(fields,target,covered){
        if(fields.length!==62)throw Error('Feature count changed');
        batch.set(fields,at);
        at+=fields.length;
        batch[at++]=target;
        batch[at++]=covered;
        if(at===batch.length)flush();
    }
    try{
        for(const points of layouts)simulate(points,geometry,random,row);
        flush();
    }finally{
        closeSync(file);
    }
}
