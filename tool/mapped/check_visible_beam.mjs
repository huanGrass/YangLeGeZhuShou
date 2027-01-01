// Compare every first-pick score, including ties and rejected routes.
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {resolve} from 'node:path';
import {beamSearch} from '../../policy/supply_beam.mjs';
import {visiblePicks} from '../../policy/snapshot_sequence.mjs';

if(!process.argv[2]) throw Error('Expected a path to review.node');
const {visibleBeam}=createRequire(import.meta.url)(resolve(process.argv[2]));
assert.equal(typeof visibleBeam,'function');

// A click group is a prefix of the reviewed move's own route. The two
// index maps need not be in either score order or screenshot order.
{
    const cards=[1,1,1,2,2,2,3,4,5].map(face=>({face,parents:[]}));
    const view={cards,tray:[]};
    const frame={view,index:[4,6,5,0,2,1,3,7,8]};
    const observation={v:{active:168},index:[2,1,0,4,5,3,6,7,8]};
    const session={mappedOrdinary:true,observation,prefix:[0,1,2,3,4,5,6]};
    const picks=(opts={})=>visiblePicks({matched:true,session,frame},
        {index:5,scoreMode:'beam',...opts});
    const six=[5,6,4,2,1,0];
    assert.deepEqual(picks(),six);
    assert.equal(picks({index:6}),null);
    assert.equal(picks({risk:'probe'}),null);
    assert.equal(picks({item:'undo'}),null);
    observation.v.active=18;
    assert.equal(picks(),null);
    observation.v.active=165;
    assert.deepEqual(picks(),six.slice(0,3)); // recheck after the first triple
    view.tray=[1,1];
    assert.equal(picks(),null); // first pick would already clear
    view.tray=[1,3,4];
    assert.deepEqual(picks(),six.slice(0,2)); // second pick clears at four
    view.tray=[3,4,5];
    assert.equal(picks(),null); // second pick would occupy a fifth slot
    view.tray=[3,4];
    assert.deepEqual(picks(),six.slice(0,3));
    view.tray=[3,4,5,6];
    assert.equal(picks(),null);
    observation.v.active=168;
    view.tray=[];
    cards[4].blind=true;
    assert.deepEqual(picks(),six.slice(0,3));
    cards[4].blind=false;
    cards[8].parents=[2];
    assert.deepEqual(picks(),six.slice(0,5));
    cards[8].parents=[];
    view.tray=[4,5,6,7];
    assert.deepEqual(picks(),six); // two triples with room between them
    view.tray.push(8);
    assert.equal(picks(),null); // picking the second card would fill the tray
    view.tray=[4,5,6];
    cards[3].face=3;
    assert.deepEqual(picks(),six.slice(0,4)); // stop before an unsafe tail
}
// Picking the two 11s would restore the previous tray. A tile could
// reappear exactly where the last 11 was taken. Its face is unknown.
{
    const slots=[[80,80,false,[]],[40,80,false,[0]],[120,80,false,[0]],
        [80,80,false,[0,1,2]],[240,80,false,[]],[320,80,false,[]],[400,80,false,[]]];
    const card=slot=>({slot,x:slots[slot][0],y:80,face:slot<=2?11:slot,parents:[]});
    const index=[0,1,2,3,4];
    const frame={index,view:{cards:[1,2,4,5,6].map(card),tray:[6,12,3,8,11]}};
    const game={matched:true,frame,round:{slots,taken:new Set([0]),pitch:80},
        beforePick:{cards:[0,4,5,6].map(card),tray:[6,12,3,8]},
        session:{mappedOrdinary:true,lastPick:{id:1},prefix:[0,1],observation:{index,v:{active:30}}}};
    const pick=()=>visiblePicks(game,{index:0,scoreMode:'beam'});
    assert.equal(pick(),null);
    slots[3][0]=120;
    assert.deepEqual(pick(),[0,1]);
    slots[3][0]=80;
    game.beforePick=null;
    assert.deepEqual(pick(),[0,1]);
}
let calls=0;
globalThis.visibleBeam=buffer=>{
    calls++;
    const result=visibleBeam(buffer);
    assert.notEqual(result,-2);
    return result;
};
let seed=1821;
function random(n){
    seed=(Math.imul(seed,1664525)+1013904223)>>>0;
    return Math.floor(n*seed/4294967296);
}
function compare(v,paths,depths,opt,supported=true){
    const before=calls;
    function evaluate(nativeBeam){
        const firstScores=Array(v.cards.length);
        let best;
        const route=opt.clock?undefined:[];
        const chosen=beamSearch(v,paths,depths,{...opt,nativeBeam,firstScores,route,report:x=>best=x});
        if(route){
            assert.ok(route.length<=6 && new Set(route).size===route.length);
            assert.equal(route[0]??-1,chosen);
        }
        return {chosen,firstScores,best,route};
    }
    assert.deepEqual(evaluate(true),evaluate(false));
    assert.equal(calls,before+Number(supported));
}

const base={steps:14,width:36,cost:2,discount:.96,cover:-2};
for(let j=0;j<180;j++){
    const n=[1,8,19,32,33,64,65,96,97][j%9];
    const cards=[], paths=[], depths=[], leaf=Array(n).fill(true);
    const tray=Array.from({length:j%7},(_,k)=>1+(k+(j%3?0:k))%5);
    for(let i=0;i<n;i++){
        const known=!i || random(8)>0;
        const path=known?[i]:null;
        if(known && i && random(4)){
            // Include high-index ready cards as blockers too.
            const p=random(i);
            if(paths[p] && paths[p].length<10){
                path.push(...paths[p]);
                leaf[p]=false;
            }
        }
        paths.push(path);
        cards.push({id:i,face:known?1+random(17):0,ready:path?.length===1});
        depths.push(j%4?random(10)+Math.sqrt(random(30)):0);
    }
    const v={tray,cards,lastUndo:j%2?0:null};
    compare(v,paths,depths,{...base,leaf,wideBeam:true,
        width:[1,8,36,28][j%4],steps:j%5?14:1,transferCost:j%3?48:0,
        stranded:j%4?3:0,variety:-.8,supply:1.1,extra:j%7?0:3},n<=96);
    // Late color play can score reserve leaves separately, and a partial
    // board cannot certify leaves. Neither case may change any route score.
    for(let i=0;i<n;i++)cards[i].reserve=!!leaf[i] && i%4===0;
    compare(v,paths,depths,{...base,leaf,reserve:2.8,width:28,wideBeam:true},n<=96);
    compare(v,paths,depths,{...base,width:30,wideBeam:true},n<=96);
}
const v={tray:[1,1],cards:[{id:1,ready:true,face:1},{id:2,ready:true,face:1}]};
v.cards[1].reserve=true;
compare(v,[[0],[1]],[1,8],{...base,leaf:[true,true],reserve:2.8});
for(const other of [{},{exposure:2},{pairDebt:.5},{safety:1},{diversity:1}]){
    compare(v,[[0],[1]],[0,0],{...base,leaf:[true,true],...other},!Object.keys(other).length);
}
// The visible route ends at payout. Include the seventh slot, a newly
// revealed timer, cards back from undo, and the full unsigned 32-bit mask.
for(let j=0;j<180;j++){
    const n=[1,9,34,48,65,96,97][j%7],lightningGoal=j%4<2?10:12;
    const collected=j%2?lightningGoal-1:random(lightningGoal);
    const cards=[],paths=[],depths=[];
    for(let i=0;i<n;i++){
        const face=i<32 && (!i || !(j%7) || random(3)===0)?17:1+random(16);
        const p=i && random(2)?random(i):null;
        const path=p===null?[i]:[i,...paths[p]];
        const ready=path.length===1;
        cards.push({id:i,face,ready,gold:face===17&&ready?1+random(4):0});
        paths.push(path);
        depths.push(random(5)+Math.sqrt(random(40)));
    }
    const tray=[1,3,7,1,2,4].slice(0,j%4?6:random(7));
    const v={tray,cards,lastUndo:j%6?null:1,items:{shuffle:j%3>0,revive:j%2===0},collected,lightningGoal};
    compare(v,paths,depths,{...base,wideBeam:true,clock:{take:1.5,miss:4},width:30,
        transferCost:j%3?0:48,steps:1+random(14),stranded:3,discount:.96},n<=96);
}
const timers=Array.from({length:32},(_,id)=>({id,face:17,ready:true,gold:1+id%4}));
compare({tray:[17,17],cards:timers,collected:8,items:{revive:false}},
        timers.map((_,i)=>[i]),timers.map(()=>2),{...base,clock:{take:4,miss:12}});
const last={tray:[2,2,3,4,5,6],cards:[timers[0]],collected:9,items:{revive:false}};
compare(last,[[0]],[0],{...base,clock:{take:0,miss:0}});
compare({...last,collected:8},[[0]],[0],{...base,clock:{take:4,miss:12}});
for(const collected of [9,10,11])
    compare({...last,lightningGoal:12,collected},[[0]],[0],{...base,clock:{take:4,miss:12}});
// A host unable to accept the request must fall back to JS.
globalThis.visibleBeam=()=>-2;
compare(v,[[0],[1]],[0,0],{...base,leaf:[true,true]},false);
for(const bytes of [0,7,8*14,8*20,8*(14+6*97)]) assert.equal(visibleBeam(new ArrayBuffer(bytes)),-2);
const bad=new Float64Array(20);
bad.set([36,14,7,0,0,0,0,-2,.72,.24,0,0,0,.96,1,1,2,0,0,0]);
for(const [i,x] of [[0,37],[1,Infinity],[5,-1],[14,18],[15,NaN],[15,16],[17,1],[18,2**32]]){
    const copy=bad.slice();
    copy[i]=x;
    assert.equal(visibleBeam(copy.buffer),-2);
}
const timed=new Float64Array(24);
timed.set(bad);timed[14]=17;timed[15]=17;
timed.set([9,0,4,12],20);
for(const [i,x] of [[14,1],[15,80],[20,10],[21,2],[22,Infinity],[23,NaN]]){
    const copy=timed.slice();
    copy[i]=x;
    assert.equal(visibleBeam(copy.buffer),-2);
}
const twelve=new Float64Array(25);
twelve.set(timed);
twelve[4]=0x7e; // six distinct occupied slots
twelve[6]=6;
for(const goal of [-1,0,1.5,9,321]){
    twelve[24]=goal;
    assert.equal(visibleBeam(twelve.buffer),-2);
}
twelve[24]=12;
assert.equal(visibleBeam(twelve.slice().buffer),-1);
twelve[20]=11;
assert.equal(visibleBeam(twelve.buffer),0);
assert.equal(visibleBeam(timed.buffer),0);
console.log(calls,'native visible searches matched JS, fallback and buffer checks passed.');
