// Paired offline games on verified templates. The simulator owns the deal
// and the random streams. PlayHint sees geometry and one observation at a time.
import {existsSync,readFileSync,writeFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {createRequire} from 'node:module';
import {setPriority} from 'node:os';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
import {parseArgs} from 'node:util';
import {Worker,isMainThread,parentPort,workerData} from 'node:worker_threads';
import {branchPlans,twinPlans} from '../../policy/review_profiles.mjs';
import {snapshots} from './snapshot_trials.mjs';

const json=path=>JSON.parse(readFileSync(path,'utf8'));
const local=path=>pathToFileURL(resolve(path)).href;
const fixtureHash=entry=>entry.quotas && createHash('sha256').update(JSON.stringify(entry)).digest('hex');
const itemKeys=['move_out','revive','undo','shuffle'];
function check(ok,issue){
    if(!ok)throw Error(issue);
}

async function main(){
    const {values}=parseArgs({options:{
        maps:{type:'string'},keys:{type:'string'},policy:{type:'string',default:'policy'},
        addon:{type:'string'},world:{type:'string'},game:{type:'string',default:'experiments/math-policy/game.mjs'},
        count:{type:'string'},seed:{type:'string'},out:{type:'string'},
        jobs:{type:'string',default:'1'},frames:{type:'boolean',default:false},
        review:{type:'string'},measure:{type:'boolean',default:false},snapshot:{type:'string'},mix:{type:'string'},
        'without-supply':{type:'boolean',default:false},'discovery-order':{type:'boolean',default:false},
        'learn-at':{type:'string'},'history-from':{type:'string'},auto:{type:'boolean'},items:{type:'string'}
    }});
    const {maps,out,world,addon,policy}=values;
    if(values.snapshot!==undefined)check(['first','repeat','single','multi'].includes(values.snapshot) &&
        !values.review && !(world && values.snapshot==='multi'),
        '--snapshot first|repeat|single|multi excludes --review, multi requires ordinary maps');
    if(values.auto)check(values.snapshot,'--auto requires --snapshot');
    if(values['discovery-order'])check(values.snapshot,'--discovery-order requires --snapshot');
    if(values['without-supply'])check(!['first','repeat'].includes(values.snapshot),
        '--without-supply requires a complete layout');
    if(values.items!==undefined){
        const keys=values.items==='none'?[]:values.items.split(',');
        check(new Set(keys).size===keys.length && keys.every(k=>itemKeys.includes(k)),
            '--items expects none or a comma-separated subset of '+itemKeys.join(','));
        values.items=itemKeys.filter(k=>keys.includes(k));
    }
    if(values.mix!==undefined)check(!world && ['balanced16','uneven15'].includes(values.mix),
        '--mix balanced16|uneven15 requires ordinary maps');
    check((values.snapshot==='repeat')===(values['history-from']!==undefined),
        'Use --snapshot repeat with --history-from, or omit both');
    if(values['learn-at']!==undefined){
        check(values.snapshot==='first' && /^\d+(,\d+)*$/.test(values['learn-at']),
            '--learn-at expects comma-separated step counts for --snapshot first');
        values.limits=values['learn-at'].split(',').map(Number);
        check(values.limits.every(Number.isSafeInteger),'Invalid step limit');
    }
    if(values.review)check(!world && addon && (branchPlans.includes(values.review)||twinPlans.includes(values.review)),
        'Review selection requires a complete ordinary template and native reviewer');
    check(maps&&out&&values.keys&&values.seed&&values.count,'Need --maps --keys --seed --count --out');
    check(!existsSync(out),'Output already exists');
    const keys=values.keys.split(','),catalog=json(maps);
    check(keys.length===new Set(keys).size&&keys.every(key=>
        (world?/^[cg]\d+$/ : /^\d+$/).test(key)&&catalog[key]),'Unknown or duplicate layout');
    const fixtures=new Map();
    for(const key of keys)if(catalog[key].quotas){
        check(!values.mix,'--mix would replace the archive counts');
        fixtures.set(key,fixtureHash(catalog[key]));
    }
    const [count,seed,jobs]=[values.count,values.seed,values.jobs].map(Number);
    check([count,jobs,seed].every(Number.isSafeInteger)&&count>0&&count<=0xffffffff&&
        jobs>0&&jobs<=64&&seed>=0,
        'Invalid count, jobs or seed');
    // Refuse to silently benchmark the JavaScript fallback of a native build.
    const needsNative=readFileSync(resolve(policy,'screen_strategy.mjs'),'utf8').includes('template_review.mjs');
    check(needsNative===!!addon,needsNative?'Missing --addon for this policy':'Unexpected --addon for baseline');
    const results=Object.fromEntries(keys.map(key=>[key,Array(count)]));
    const start=Date.now(),workers=Math.min(jobs,count);
    // A worker that finishes a short game can take the next deal without
    // waiting for longer searches. Only the round index determines the seed.
    const counters=new BigUint64Array(new SharedArrayBuffer(8*keys.length));
    let done=0;
    setPriority(0,10);
    await Promise.all(Array.from({length:workers},()=>new Promise((ok,fail)=>{
        const task=new Worker(new URL(import.meta.url),{
            workerData:{...values,keys,seed,count,counters}
        });
        task.on('message',({key,round,result})=>{
            check(!results[key][round],'Duplicate trial');
            // Persist rule changes so compare.py can reject mismatched trials.
            if(values.items && values.items.length!==itemKeys.length)result.items=values.items;
            if(values.mix)result.mix=values.mix;
            if(fixtures.has(key))result.fixture=fixtures.get(key);
            if(values['without-supply'])result.withoutSupply=true;
            if(values['discovery-order'])result.discoveryOrder=true;
            if(values.auto)result.auto=true;
            if(values.snapshot)result.snapshot=values.snapshot;
            results[key][round]=result;
            if(++done%512===0)console.log(out,done,Math.round((Date.now()-start)/1000)+'s');
        });
        task.once('error',fail);
        task.once('exit',code=>code?fail(Error('Worker exit '+code)):ok());
    })));
    check(done===keys.length*count,'Missing trial');
    if(addon && !['first','repeat'].includes(values.snapshot))for(const key of keys)
        check(results[key].some(r=>r.checked),'Native review did not run on '+key);
    writeFileSync(out,JSON.stringify(results),{flag:'wx'});
    for(const key of keys){
        const won=results[key].filter(row=>!row.left).length;
        console.log(key,won+'/'+count,(won*100/count).toFixed(2)+'%');
    }
}

// Archive quotas describe the layout, not the shuffled faces. Discard the
// original numbering exactly as the Dart decoder does. In particular, do
// not use the random permutation chosen for the current deal.
function quotas(plain,rotating=[]){
    return Array.from({length:16},(_,i)=>{
        const count=rotating.filter(f=>f===i+1).length;
        return [count+plain.filter(f=>f===i+1).length,count];
    }).filter(([n])=>n).sort(([a,b],[c,d])=>a-c||b-d);
}

// Round-robin triples preserve the original benchmark's deal order when
// an archive describes a balanced distribution. No symbol IDs are supplied.
function archiveGroups(pairs,size){
    check(Array.isArray(pairs) && pairs.length>0 && pairs.length<=16 &&
        pairs.every(([n,r])=>Number.isInteger(n)&&n>0&&n%3===0&&r===0) &&
        pairs.reduce((a,[n])=>a+n,0)===size,'Invalid ordinary quotas');
    const counts=pairs.map(([n])=>n).sort((a,b)=>b-a);
    const groups=[];
    for(let i=0;i<counts[0];i+=3)
        for(let j=0;j<counts.length && counts[j]>i;j++)groups.push(j,j,j);
    return groups;
}

function daily(game,fixture,mix){
    const {Game,geometry,random,shuffle}=game;
    const slots=fixture.slots??fixture;
    const kinds=fixture.quotas?.length??(mix==='balanced16'?16:15);
    if(mix==='uneven15')check(slots.length>=90,'Need two sets of triples for uneven15');
    const board=geometry(slots.map(s=>s.slice(0,2)));
    board.slots.forEach((s,i)=>s[2]=slots[i][3]===2);
    board.order.sort((a,b)=>board.slots[a][2]-board.slots[b][2]);
    const groups=fixture.quotas?archiveGroups(fixture.quotas,slots.length):slots.map((_,i)=>{
        const group=Math.floor(i/3);
        return mix==='uneven15' && group>=12 && group<15 ? group-12 : group%kinds;
    });
    return {
        mode:'ordinary',template:board.slots,supply:{quotas:quotas(groups.map(i=>i+1))},
        deal(id){
            const rng=random(id);
            const symbols=shuffle(Array.from({length:kinds},(_,i)=>i+1),rng);
            // Move one triple from each of three kinds to three others.
            // The random permutation chooses the affected kinds per deal.
            const faces=shuffle(groups.map(i=>symbols[i]),rng);
            const state=new Game(board,faces,true,id,'linked');
            if(workerData.items)for(const k of itemKeys)if(!workerData.items.includes(k))state.items[k]=0;
            return {
                observe:()=>state.observe(),
                get left(){return state.left;},
                get undoFace(){return state.undo?.c?.face??null;},
                step(action,view){state.step(action,view);}
            };
        }
    };
}

function special(game,rules,key,fixture){
    const {random,shuffle}=game;
    const {geometry,GoldBoard}=rules;
    const {slots,base,free}=fixture;
    const g=geometry(slots),rotating=key.startsWith('c');
    const colors=rotating?base.flatMap((f,i)=>f?[i]:[]):[];
    if(rotating){
        const pool=base.filter(Boolean);
        check(pool.length>0 && pool.length<=24 && pool.every(f=>
            Number.isInteger(f) && f>=1 && f<=16 && pool.filter(x=>x===f).length===3),
            'Expected one triple per rotating symbol');
    }
    check(slots.length===base.length&&base.filter(f=>!f).length===free.length,'Invalid deal');
    const goal=fixture.lightningGoal??10;
    const lightningAllowance=rotating?undefined:base.concat(free).filter(f=>f===17).length-goal;
    check(rotating || (Number.isInteger(goal) && goal>0 && lightningAllowance>=0),'Invalid lightning goal');
    const supply={quotas:quotas(free,rotating?base:[])};
    // archive.dart writes both the anonymous quotas and a deal pool for
    // the simulator. Do not let a stale pool silently change the test.
    if(fixture.quotas)check(JSON.stringify(fixture.quotas)===JSON.stringify(supply.quotas),
        'Special archive counts disagree with the deal pool');
    if(!rotating){
        check(base.every(f=>!f||f===17),'Unexpected fixed symbol');
        supply.lightning={fixed:base.flatMap((f,i)=>f?[i]:[]),random:free.filter(f=>f===17).length,goal};
    }
    const order=slots.map((_,i)=>i).sort((i,j)=>slots[i][3]-slots[j][3]||
        slots[i][1]-slots[j][1]||slots[i][0]-slots[j][0]);
    const template=slots.map(([x,y,,kind],i)=>[x*10,y*10,kind===2,g.parents[i].map(p=>p.j)]);
    return {
        mode:rotating?'color':'gold',template,colors,lightningAllowance,supply,
        deal(id){
            const rng=random(id),deck=shuffle(free.slice(),rng);
            const state=new GoldBoard(g,{
                words:Array.from({length:4},()=>Math.floor(rng()*2**32)),
                faces:base.map(f=>f||deck.pop()),poolSize:free.length,goal
            });
            if(workerData.items)for(const k of itemKeys)if(!workerData.items.includes(k))state.left[k]=0;
            state.tokens=slots.map((_,i)=>i+1);
            const roll=base.map(f=>rotating&&!!f);
            const ids=[];
            function redistribute(marked){
                const indices=g.order.filter(i=>state.zone[i]===1&&roll[i]===marked);
                const faces=state.rng.shuffle(indices.map(i=>state.faces[i]));
                for(const i of indices)state.faces[i]=faces.pop();
            }
            if(rotating)redistribute(true);
            return {
                observe(){
                    const cards=[],seen=new Int32Array(slots.length).fill(-1);
                    ids.length=0;
                    function add(i,parents,col=-1){
                        const [x,y,,kind]=slots[i],reserve=col>=0;
                        seen[i]=cards.length;
                        ids.push(i);
                        cards.push({
                            // After a payout only positions can be matched again.
                            ...(!reserve&&!state.triggers?{slot:i}:{}),
                            x:reserve?col*80:x*10,y:reserve?1000:y*10,
                            blind:!reserve&&kind===2,face:state.faces[i],parents,reserve,
                            marked:roll[i]&&state.ready[i],gold:state.ready[i]?state.ttl[i]:0
                        });
                    }
                    for(const i of order)if(state.ready[i])add(i,[]);
                    for(let i=0;i<slots.length;i++){
                        if(state.ready[i]||state.zone[i]!==1||state.pixels[i]<16)continue;
                        const above=g.parents[i].map(p=>seen[p.j]).filter(j=>j>=0);
                        if(above.length)add(i,above);
                    }
                    state.columns.forEach((stack,j)=>{if(stack.length)add(stack.at(-1),[],j);});
                    return {pitch:80,tray:state.tray.map(i=>state.faces[i]),cards,items:{...state.left}};
                },
                get left(){return state.active;},
                get totalGold(){return state.totalGold;},
                get undoFace(){
                    return state.history.length?state.faces[state.history.at(-1)[0]]:null;
                },
                step(action){
                    const before=state.active,triggers=state.triggers;
                    if(rotating&&action==='shuffle'){
                        check(state.left.shuffle&&state.tray.length<7,'Invalid shuffle');
                        redistribute(false);
                        state.left.shuffle=0;
                        state.lastUndo=null;
                        state.events.push({a:action});
                    }else if(typeof action==='number'){
                        const slot=ids[action];
                        roll[slot]=false;
                        state.step(slot+1);
                    }else state.step(action);
                    if(rotating&&state.active<before)redistribute(true);
                    // Never score a run with a legacy simulator paying out
                    // at a different count than the map supplied to the app.
                    if(!rotating)check(state.triggers===Number(state.totalGold>=goal) &&
                        state.totalGold<=goal,'GoldBoard must honor deal.goal='+goal);
                    if(state.triggers!==triggers)return state.bonusCards;
                }
            };
        }
    };
}

async function simulate(){
    const {maps,keys,world,game,policy,addon,frames,seed,count,counters,review,measure}=workerData;
    const catalog=json(maps);
    const dailyRules=await import(local(game));
    const extra=world?await import(local(world)):null;
    globalThis.host=(_,file)=>readFileSync(resolve(policy,file),'utf8');
    let checked=0,changed=0;
    if(addon){
        const run=createRequire(import.meta.url)(resolve(addon));
        globalThis.visibleBeam=run.visibleBeam;
        globalThis.surfaceScores=run.surfaceScores;
        globalThis.templatePick=(map,state,output,prefix)=>{
            const current=new Int32Array(state)[6];
            const next=prefix?run(map,state,output,prefix):output?run(map,state,output):run(map,state);
            check(Number.isInteger(next),'Invalid native result');
            if(next!==-1){
                checked++;
                if(next!==current)changed++;
            }
            return next;
        };
    }
    const {TemplateRound}=await import(local(resolve(policy,'screen_template.mjs')));
    const {PlayHint,decide}=await import(local(resolve(policy,'screen_strategy.mjs')));
    const {snapshot,limits}=workerData;
    const histories=snapshot==='repeat'?json(workerData['history-from']):null;
    const unmapped=snapshot==='first' || snapshot==='repeat';
    const {WorldPlan}=await import(local(resolve(policy,'screen_world.mjs')));
    const selection=review?await import(local(resolve(policy,'template_review.mjs'))):null;
    for(const [group,key] of keys.entries()){
        const layout=extra?special(dailyRules,extra,key,catalog[key]):daily(dailyRules,catalog[key],workerData.mix);
        const {template,mode,colors=[],lightningAllowance}=layout;
        // Only the advisor's view changes. The game still deals exactly
        // the same cards, including fixed timers and rotating slots.
        const supply=workerData['without-supply'] ? undefined : layout.supply;
        const size=template.length;
        const rows=histories?.[key];
        const fixture=fixtureHash(catalog[key]);
        if(snapshot==='repeat')check(Array.isArray(rows) && rows.length>0 &&
            rows.every(r=>Number.isSafeInteger(r?.id) && r.history?.nodes?.length && r.fixture===fixture),
            'Missing first-deal records for '+key);
        const reviewV1=review?{layout:selection.layoutKey(template,80),plan:review}:catalog[key].reviewV1;
        check(size%3===0&&size>0,'Expected a full deck');
        const next=()=>Number(Atomics.add(counters,group,1n));
        for(let j=next();j<count;j=next()){
            // Keep the first-board experiment on its own deal stream.
            const id=seed+j+Number(world?key.slice(1):key)*(unmapped && !world?8191:37403);
            check(Number.isSafeInteger(id),'Deal number out of range');
            const sim=layout.deal(id);
            if(snapshot){
                checked=changed=0;
                const kind=world||Number(key)>=100000?'world':'daily';
                const previous=rows?.[j%rows.length];
                // The simulator seeds its deal stream with a 32-bit word.
                if(previous)check((previous.id>>>0)!==(id>>>0),'Need a separate first deal with saved history');
                const at=limits?.[j%limits.length];
                const result=snapshots(decide,sim,template,{
                    kind,snapshot,measure,frames,previous,at,rules:mode,colors,auto:workerData.auto,
                    lightningAllowance,lightningGoal:layout.supply.lightning?.goal,supply,reviewV1,discoveryOrder:workerData['discovery-order']
                });
                if(unmapped)check(!checked,'Unexpected full-map review');
                parentPort.postMessage({key,round:j,result:{id,...result,checked,changed}});
                continue;
            }
            const round=new TemplateRound(template,80);
            const lightningGoal=layout.supply.lightning?.goal;
            const history={round,original:{cloud:{mode,lightningAllowance,lightningGoal},world:{colors},supply}};
            if(reviewV1)history.original.cloud.reviewV1=reviewV1;
            let view=sim.observe();
            const hint=new PlayHint(view,history);
            function start(prior){
                const s=hint.session;
                s.rules=mode;
                if(world){
                    s.world=new WorldPlan(view,prior,s.round);
                    s.world.colors.setFaces([]);
                }
                return s;
            }
            let s=start(history);
            checked=changed=0;
            const result={id,tape:[]};
            if(measure)result.times=[];
            if(frames)Object.assign(result,{template,mode,colors,lightningAllowance,lightningGoal,supply,frames:[]});
            if(frames && reviewV1)result.reviewV1=reviewV1;
            while(sim.left){
                check(result.tape.length<size+14,'Too many actions');
                const startedAt=measure?performance.now():0;
                const action=s.decide(view,[]);
                if(measure)result.times.push(Math.round((performance.now()-startedAt)*1000));
                if(review && result.tape.length===0)
                    check(selection.ordinaryPlan(s)===review,'Ineligible review policy on '+key);
                const matched=mode==='ordinary'?s.mappedOrdinary:mode==='color'?s.mappedColor:
                    result.bonus?s.remaining?.template:s.complete&&s.round.slots;
                check(matched,'Lost template '+key+'/'+id);
                if(frames)result.frames.push({view:structuredClone(view),action});
                // Keep the historical daily replay format for comparisons.
                const target=view.cards[action];
                result.tape.push(!world&&typeof action==='number' ?
                    (target.slot??(-1-target.x/80)):action);
                if(action==null)break;
                if(typeof action==='number'){
                    const card=view.cards[action];
                    check(card?.face&&!card.parents.length,'Blocked pick');
                }else{
                    check(view.items[action]&&!result[action],'Unavailable item');
                    result[action]=sim.left;
                }
                const old=view,before=sim.left;
                const reward=sim.step(action,view);
                view=sim.observe();
                if(reward){
                    result.paid=before;
                    result.bonus=reward;
                    result.payAt=result.tape.length;
                    if(!sim.left)break;
                    hint.frame={view:old};
                    check(hint.afterBonus(view),'Unrecognized reward '+key+'/'+id);
                    s=start(null);
                }else s.confirm();
                check(sim.left===size-s.cleared,'Count mismatch '+key+'/'+id);
            }
            result.left=sim.left;
            if(addon)Object.assign(result,{checked,changed});
            parentPort.postMessage({key,round:j,result});
        }
    }
}

if(isMainThread)await main();
else await simulate();
