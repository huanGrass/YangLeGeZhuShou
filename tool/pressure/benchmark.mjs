// A reproducible smoke test on a layout omitted from the training corpus.
// Strip the simulator's slot handles before constructing any observations.
import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
import {Game,deal,maps} from '../../experiments/math-policy/game.mjs';

const count=Number(process.argv[2]??128);
if(!Number.isSafeInteger(count) || count<1)throw Error('Expected a positive game count');
const path=file=>resolve(process.argv[3]??'policy',file);
globalThis.host=(op,file)=>{
    if(op!=='module')throw Error(op);
    return readFileSync(path(file),'utf8');
};
const {PlayHint}=await import(pathToFileURL(path('screen_strategy.mjs')));
const {WorldPlan}=await import(pathToFileURL(path('screen_world.mjs')));

function play(seed){
    const game=new Game(maps.map40,deal('map40',seed),true,seed,'linked');
    let session;
    for(let step=0;game.left;step++){
        if(step>maps.map40.slots.length+12)throw Error('Unexpected game length');
        const frame=game.observe();
        const view={...frame,cards:frame.cards.map(({slot,...visible})=>visible)};
        if(!session){
            session=new PlayHint(view).session;
            session.rules='auto';
            session.world=new WorldPlan(view,{file:true,corners:new Map()},session.round);
            session.world.colors.setFaces([]);
        }
        const action=session.decide(view,[]);
        if(action===null)break;
        game.step(action,frame);
        session.confirm();
    }
    return game.left;
}

console.log('seed,remaining');
let won=0;
for(let i=0;i<count;i++){
    const seed=223501+i,left=play(seed);
    if(!left)won++;
    console.log([seed,left].join(','));
}
console.error('map40',won,'/',count);
