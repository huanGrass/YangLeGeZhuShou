// Paired offline games on verified templates. The simulator owns the deal
// and the random streams. PlayHint sees geometry and one observation at a time.
import {existsSync,readFileSync,writeFileSync} from 'node:fs';
import {createRequire} from 'node:module';
import {setPriority} from 'node:os';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
import {parseArgs} from 'node:util';
import {Worker,isMainThread,parentPort,workerData} from 'node:worker_threads';

const json=path=>JSON.parse(readFileSync(path,'utf8'));
const local=path=>pathToFileURL(resolve(path)).href;
function check(ok,issue){
    if(!ok)throw Error(issue);
}

async function main(){
    const {values}=parseArgs({options:{
        maps:{type:'string'},keys:{type:'string'},policy:{type:'string',default:'policy'},
        addon:{type:'string'},world:{type:'string'},game:{type:'string',default:'experiments/math-policy/game.mjs'},
        count:{type:'string'},seed:{type:'string'},out:{type:'string'},
        jobs:{type:'string',default:'1'},frames:{type:'boolean',default:false}
    }});
    const {maps,out,world,addon,policy}=values;
    check(maps&&out&&values.keys&&values.seed&&values.count,'Need --maps --keys --seed --count --out');
    check(!existsSync(out),'Output already exists');
    const keys=values.keys.split(','),catalog=json(maps);
    check(keys.length===new Set(keys).size&&keys.every(key=>
        (world?/^[cg]\d+$/ : /^\d+$/).test(key)&&catalog[key]),'Unknown or duplicate layout');
    const [count,seed,jobs]=[values.count,values.seed,values.jobs].map(Number);
    check([count,jobs,seed].every(Number.isSafeInteger)&&count>0&&jobs>0&&jobs<=64&&seed>=0,
        'Invalid count, jobs or seed');
    // Refuse to silently benchmark the JavaScript fallback of a native build.
    const needsNative=readFileSync(resolve(policy,'screen_strategy.mjs'),'utf8').includes('template_review.mjs');
    check(needsNative===!!addon,needsNative?'Missing --addon for this policy':'Unexpected --addon for baseline');
    const results=Object.fromEntries(keys.map(key=>[key,Array(count)]));
    const start=Date.now(),workers=Math.min(jobs,count);
    let done=0;
    setPriority(0,10);
    await Promise.all(Array.from({length:workers},(_,worker)=>new Promise((ok,fail)=>{
        const task=new Worker(new URL(import.meta.url),{
            workerData:{...values,keys,seed,count,worker,workers}
        });
        task.on('message',({key,round,result})=>{
            check(!results[key][round],'Duplicate trial');
            results[key][round]=result;
            if(++done%512===0)console.log(out,done,Math.round((Date.now()-start)/1000)+'s');
        });
        task.once('error',fail);
        task.once('exit',code=>code?fail(Error('Worker exit '+code)):ok());
    })));
    check(done===keys.length*count,'Missing trial');
    if(addon)for(const key of keys)
        check(results[key].some(r=>r.checked),'Native review did not run on '+key);
    writeFileSync(out,JSON.stringify(results),{flag:'wx'});
    for(const key of keys){
        const won=results[key].filter(row=>!row.left).length;
        console.log(key,won+'/'+count,(won*100/count).toFixed(2)+'%');
    }
}

function daily(game,slots){
    const {Game,geometry,random,shuffle}=game;
    const board=geometry(slots.map(s=>s.slice(0,2)));
    board.slots.forEach((s,i)=>s[2]=slots[i][3]===2);
    board.order.sort((a,b)=>board.slots[a][2]-board.slots[b][2]);
    return {
        mode:'ordinary',template:board.slots,
        deal(id){
            const rng=random(id);
            const symbols=shuffle(Array.from({length:15},(_,i)=>i+1),rng);
            const faces=shuffle(Array.from(slots,(_,i)=>symbols[Math.floor(i/3)%15]),rng);
            const state=new Game(board,faces,true,id,'linked');
            return {
                observe:()=>state.observe(),
                get left(){return state.left;},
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
    check(!rotating||colors.length===24,'Incomplete color layout');
    check(slots.length===base.length&&base.filter(f=>!f).length===free.length,'Invalid deal');
    const order=slots.map((_,i)=>i).sort((i,j)=>slots[i][3]-slots[j][3]||
        slots[i][1]-slots[j][1]||slots[i][0]-slots[j][0]);
    const template=slots.map(([x,y,,kind],i)=>[x*10,y*10,kind===2,g.parents[i].map(p=>p.j)]);
    return {
        mode:rotating?'color':'gold',template,colors,
        deal(id){
            const rng=random(id),deck=shuffle(free.slice(),rng);
            const state=new GoldBoard(g,{
                words:Array.from({length:4},()=>Math.floor(rng()*2**32)),
                faces:base.map(f=>f||deck.pop()),poolSize:free.length
            });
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
                    if(state.triggers!==triggers)return state.bonusCards;
                }
            };
        }
    };
}

async function simulate(){
    const {maps,keys,world,game,policy,addon,frames,seed,count,worker,workers}=workerData;
    const catalog=json(maps);
    const dailyRules=await import(local(game));
    const extra=world?await import(local(world)):null;
    globalThis.host=(_,file)=>readFileSync(resolve(policy,file),'utf8');
    let checked=0,changed=0;
    if(addon){
        const run=createRequire(import.meta.url)(resolve(addon));
        globalThis.templatePick=(map,state)=>{
            const current=new Int32Array(state)[6];
            const next=run(map,state);
            check(Number.isInteger(next),'Invalid native result');
            if(next!==-1){
                checked++;
                if(next!==current)changed++;
            }
            return next;
        };
    }
    const {TemplateRound}=await import(local(resolve(policy,'screen_template.mjs')));
    const {PlayHint}=await import(local(resolve(policy,'screen_strategy.mjs')));
    const {WorldPlan}=await import(local(resolve(policy,'screen_world.mjs')));
    for(const key of keys){
        const layout=extra?special(dailyRules,extra,key,catalog[key]):daily(dailyRules,catalog[key]);
        const {template,mode,colors=[]}=layout;
        const size=template.length;
        check(size%3===0&&size>0,'Expected a full deck');
        for(let j=worker;j<count;j+=workers){
            const id=seed+j+Number(world?key.slice(1):key)*37403;
            const sim=layout.deal(id),round=new TemplateRound(template,80);
            const history={round,original:{cloud:{mode},world:{colors}}};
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
            if(frames)Object.assign(result,{template,mode,colors,frames:[]});
            while(sim.left){
                check(result.tape.length<size+14,'Too many actions');
                const action=s.decide(view,[]);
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
