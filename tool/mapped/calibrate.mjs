// Prepare an optional, versioned review choice before distributing a map.
// Runs locally only. No application data, publishing or in-game simulation.
import {mkdirSync,readFileSync,writeFileSync} from 'node:fs';
import {gunzipSync,gzipSync} from 'node:zlib';
import {resolve,join} from 'node:path';
import {parseArgs} from 'node:util';
import {execFileSync} from 'node:child_process';
import {pathToFileURL} from 'node:url';
import {strict as assert} from 'node:assert';
import {ordinaryShape} from '../../policy/supply_policy.mjs';
import {profiles} from '../../policy/review_profiles.mjs';
import {layoutKey,plansFor} from '../../policy/template_review.mjs';
import {chooseReview} from './choose_review.mjs';

export function describe(slots,geometry){
    assert(Array.isArray(slots) && slots.length>0 && slots.length<=320 && slots.length%3===0);
    for(const [i,s] of slots.entries())assert(Array.isArray(s) && s.length===4 &&
        s.every(Number.isInteger) && s[2]>0 && s[2]<=2048 && (!i || slots[i-1][2]>=s[2]) &&
        s[3]>=1 && s[3]<=3 && s[0]>=0 && s[1]>=0 && s[0]<=1024 && s[1]<=1024);
    const {slots:template}=geometry(slots.map(s=>s.slice(0,2)));
    template.forEach((v,i)=>{
        v[2]=slots[i][3]===2;
        assert(v[3].every(j=>slots[j][2]>slots[i][2]),'Invalid layer order');
    });
    const shape=ordinaryShape({
        slots:template.map((s,i)=>[s[2]?'blind_box':'board',i+1,0]),
        parents:template.map(s=>s[3])
    });
    const plans=plansFor(shape);
    const layout=layoutKey(template,80);
    assert(layout);
    // Recalibration should have to beat the plan installed on this board.
    const local=profiles.get(layout);
    return {layout,baseline:plans.includes(local)?local:plans[0],plans};
}

// Retain the original benchmark seed and slot indices across formats.
// Only the simulator requires four columns. Never write them back to v2.
export function calibrationSlots(map,version){
    if(map.mode!=='ordinary' || map.slots.length>320)return null;
    let stock;
    if(version===2){
        assert(!('lightning' in map || 'colorSlots' in map));
        assert(Array.isArray(map.quotas) && map.quotas.length<=16);
        stock=map.quotas.map(pair=>{
            assert(Array.isArray(pair) && pair.length===2 && Number.isInteger(pair[0]) && pair[1]===0);
            return pair[0];
        }).filter(Boolean);
    }else{
        assert.equal(version,1);
        if(map.collectCount || map.colorSlots.length || map.lightningSlots.length || map.lightningInPool)return null;
        stock=Object.values(map.counts).filter(Boolean);
    }
    const supported=stock.length===15 && stock.every(x=>Number.isInteger(x)&&x>0&&x%3===0) &&
        Math.max(...stock)-Math.min(...stock)<=3 &&
        stock.reduce((a,b)=>a+b,0)===map.slots.length;
    if(!supported)return null;
    if(version===1)return map.slots;
    return map.slots.map((slot,i)=>{
        assert(Array.isArray(slot) && slot.length===3 && (slot[2]===0 || slot[2]===1));
        return [slot[0],slot[1],map.slots.length-i,slot[2]+1];
    });
}

async function main(){
    const root=resolve(import.meta.dirname,'../..');
    const {values:{input,addon,out,game,count,jobs}}=parseArgs({options:{
        input:{type:'string'},addon:{type:'string'},out:{type:'string'},
        game:{type:'string',default:join(root,'experiments/math-policy/game.mjs')},
        count:{type:'string',default:'128'},jobs:{type:'string',default:'4'}
    }});
    assert(input && addon && out,'Expected --input day.json.gz --addon review.node --out NEW_DIRECTORY');
    assert(Number.isInteger(+count) && +count>=64 && +count<=4096,'Expected 64..4096 deals per batch');
    assert(Number.isInteger(+jobs) && +jobs>0 && +jobs<=64);
    const {geometry}=await import(pathToFileURL(resolve(game)));
    const data=JSON.parse(gunzipSync(readFileSync(input),{maxOutputLength:262144}));
    assert([1,2].includes(data.version) && /^\d{4}-\d\d-\d\d$/.test(data.date));
    const layouts={},tests={},keys={};
    for(const [name,offset] of [['daily',90000],['world',100000]]){
        const map=data[name];
        const key=String(offset+Number(data.date.slice(-2)));
        if(data.version===1)assert.equal(map.level,Number(key));
        delete map.reviewV1;
        const slots=calibrationSlots(map,data.version);
        if(!slots)continue;
        tests[name]=describe(slots,geometry);
        keys[name]=key;
        layouts[key]=slots;
    }
    mkdirSync(out);
    const write=(name,d)=>writeFileSync(join(out,name),JSON.stringify(d,null,2)+'\n',{flag:'wx'});
    const seeds=[111631883,421838351];
    write('plan.json',{date:data.date,seeds,count:+count,jobs:+jobs,tests});
    write('maps.json',layouts);
    const summary={};
    for(const [name,{plans,baseline,layout}] of Object.entries(tests)){
        const key=keys[name];
        const results=Object.fromEntries(plans.map(k=>[k,[]]));
        // Reverse the order on the second sweep to reduce thermal bias.
        for(const [b,seed] of seeds.entries()){
            for(const plan of b?[...plans].reverse():plans){
                const path=join(out,name+'-'+b+'-'+plan+'.json');
                execFileSync(process.execPath,[join(import.meta.dirname,'benchmark.mjs'),
                    '--maps',join(out,'maps.json'),'--keys',key,'--game',game,'--seed',String(seed),
                    '--count',count,'--jobs',jobs,'--review',plan,'--measure',
                    '--addon',addon,'--policy',join(root,'policy'),'--out',path],{stdio:'inherit'});
                const batch=JSON.parse(readFileSync(path))[key];
                assert(batch.length===+count && batch.every((r,i)=>r.id===seed+37403*Number(key)+i));
                results[plan].push(batch);
            }
        }
        const decision=chooseReview(baseline,results);
        data[name].reviewV1={layout,plan:decision.plan};
        summary[name]={layout,...decision};
        console.log(name,decision);
    }
    write('summary.json',summary);
    const raw=JSON.stringify(data);
    assert(Buffer.byteLength(raw)<=262144);
    const encoded=gzipSync(raw);
    assert(encoded.length<=65536);
    writeFileSync(join(out,data.date+'.json.gz'),encoded,{flag:'wx'});
}
if(process.argv[1] && import.meta.url===pathToFileURL(resolve(process.argv[1])).href)await main();
