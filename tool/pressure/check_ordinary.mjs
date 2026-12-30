// Geometry, replay and mode boundaries for openings without a full template.
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {resolve} from 'node:path';
import {ScreenRound} from '../../policy/screen_memory.mjs';
import {OpeningSession} from '../../policy/screen_opening.mjs';
import {measures,surfacePressure} from '../../policy/screen_pressure.mjs';
import {first,second,output,bias} from '../../policy/ordinary_weights.mjs';
import {preferVisibleMatch} from '../../policy/template_review.mjs';

assert.equal(first.length,48);
assert(first.every(row=>row.length===63 && row.every(Number.isFinite)));
assert.equal(second.length,24);
assert(second.every(row=>row.length===49 && row.every(Number.isFinite)));
assert.equal(output.length,24);
assert([...output,bias].every(Number.isFinite));

const center=128+512*128;
const sites=[center,null,center+8,center+4,center+4+4*512];
const picks=[center+4,center,center+8,center+8];
const basic=measures(sites,picks);
const detail=measures(sites,picks,true);
assert.deepEqual(detail.map(row=>row?.slice(0,38)??null),basic);
assert.deepEqual(detail[0].slice(38),[
    1,2,0,0, 1,0,1,1,1, 1,0,0,0,0, 1,1,1,3,2, 0,0,0,0,0
]);
assert.equal(detail[3][38],0);
assert.equal(detail[4][38],0);
assert.deepEqual(measures([null,null],picks,true),[null,null]);
assert.deepEqual(measures([center,center+4,center+8],[],true).map(r=>r[38]),[1,0,0]);
assert.deepEqual(measures([center,center+7,center+16],[],true).map(r=>r[38]),[1,0,1]);

const tile=(x,y,face,parents=[])=>({x,y,face,parents,blind:false,reserve:false});
const cards=[tile(0,0,2),tile(80,0,4),tile(40,40,5,[0,1]),
    {...tile(255,155,3),blind:true}];
const view={pitch:80,tray:[],cards};
const round=new ScreenRound(view,view.pitch,new Map());
const score=(detail,visible=cards)=>surfacePressure(visible,round.site,[],detail);
const normal=score(true),original=score(false);
assert.notDeepEqual(normal.slice(0,3),original.slice(0,3));
assert.equal(normal.at(-1),6);
assert.equal(original.at(-1),8);
assert.deepEqual(score(true,cards.map(c=>({...c,face:1}))),normal);
assert.deepEqual(score(true,[{...cards[3],rim:{count:5}},{...cards[0],reserve:true}]),[7.6,0]);
assert(normal.every(Number.isFinite));
round.confirm(cards[0]);
assert.notDeepEqual(surfacePressure(cards,round.site,[round.site(cards[0])],true),normal);
round.undo(cards[0]);
assert.deepEqual(round.picks,[]);

for(const mode of ['ordinary','color','gold']){
    const session=new OpeningSession(round,80);
    session.mode='ordinary';
    session.observe(view);
    // Recognition may change the mode between observation and ranking.
    session.mode=mode;
    const want=normal;
    const pressure=session.base.memory.pressure;
    assert.deepEqual(pressure(),want);
    pressure().fill(0);
    assert.deepEqual(pressure(),want);
}
const legacy=new OpeningSession(round,80);
legacy.mode='ordinary';
legacy.legacyBatch=true;
legacy.observe(view);
assert.equal(legacy.estimateDepth,false);

const top={id:-1,face:2,ready:true,reserve:true,parents:[]};
const below={...top,id:-2,ready:false,parents:[-1]};
const board={...top,id:9,reserve:false};
const v={cards:[top,below,board]};
const session={mode:'ordinary',useOpeningSearch:true};
const action={action:-1};
assert.equal(preferVisibleMatch(session,v,action),9);
assert.equal(preferVisibleMatch(session,{...v,lastUndo:9},action),-1);
assert.equal(preferVisibleMatch(session,{cards:[top,board]},action),-1);
assert.equal(preferVisibleMatch(session,{cards:[top,below,{...board,forecast:true}]},action),-1);
for(const change of [{mode:'gold'},{mode:'color'},{remaining:{}},{complete:true},
    {useOpeningSearch:false},{legacyBatch:true},{replayingPick:true}])
    assert.equal(preferVisibleMatch({...session,...change},v,action),-1);
const checked={...action,checked:true,routes:new Map([[-1,0],[9,1]]),hidden:0};
assert.equal(preferVisibleMatch(session,v,checked),-1);
checked.routes.set(9,0);
assert.equal(preferVisibleMatch(session,v,checked),9);
// A sparse record may help rank a blind stack, but its last observed
// row is not proof of a loose tile. Keep the verified edge list intact.
const seen=cards.filter(c=>!c.parents.length).map(c=>[round.id(c)]);
function priorSession(){
    const prior=new Map([[round.signature,{nodes:seen,rounds:1}]]);
    const history=new ScreenRound(view,80,prior);
    const session=new OpeningSession(history,80);
    session.mode='ordinary';
    const obs=session.observe(view);
    return {session,obs};
}
for(const mode of ['ordinary','color']){
    const {session,obs}=priorSession();
    session.mode=mode;
    const before=structuredClone(obs);
    const memory=session.base.memory;
    const old=memory.pressure(obs.v);
    session.refineOpening(view,obs);
    assert(session.estimateDepth && session.useOpeningSearch);
    const want=obs.index.map((j,i)=>old[i]+(cards[j].blind ? .7 : .92)*(normal[j]-old[i]));
    assert.deepEqual(memory.pressure(obs.v),want);
    memory.pressure(obs.v).fill(0);
    assert.deepEqual(memory.pressure(obs.v),want);
    assert.deepEqual(obs,before);
}
{
    const {session,obs}=priorSession();
    session.mode='gold';
    session.activeGold=true;
    const before=structuredClone(obs);
    const memory=session.base.memory;
    memory.scoredWork=false;
    memory.pressure=()=>{throw Error('Used an uncertain pre-reward depth');};
    session.refineOpening(view,obs);
    assert(session.estimateDepth && memory.scoredWork);
    const want=obs.index.map(j=>j<0?0:normal[j]);
    assert.deepEqual(memory.pressure(obs.v),want);
    memory.pressure(obs.v).fill(0);
    assert.deepEqual(memory.pressure(obs.v),want);
    assert.deepEqual(obs,before);
}
for(const mode of ['ordinary','gold','color'])
for(const change of [{remaining:{}},{complete:true},{legacyBatch:true},{long:true}]){
    const {session,obs}=priorSession();
    Object.assign(session,{mode,activeGold:mode==='gold'},change);
    if(change.long)session.round.prior.nodes=Array(166).fill(seen[0]);
    const initial=session.base.memory.pressure;
    session.refineOpening(view,obs);
    assert.equal(session.base.memory.pressure,initial);
    assert(!session.estimateDepth);
    assert.equal(session.useOpeningSearch,!!change.long && mode==='ordinary');
}

if(process.argv[2]){
    const {surfaceScores}=createRequire(import.meta.url)(resolve(process.argv[2]));
    assert.equal(typeof surfaceScores,'function');
    const size=48*63+24*49+25,header=size+417;
    function request(sites,history){
        const data=new Float64Array(header+2+sites.length+history.length);
        for(let i=0;i<=416;i++)data[size+i]=Math.log(1+i);
        data.set([sites.length,history.length,...sites.map(p=>p??-1),...history],header);
        return data;
    }
    for(const n of [0,header-1,header,header+2,header+419]){
        assert.equal(surfaceScores(new Float64Array(n).buffer),0);
    }
    const valid=request([center,null],[center]);
    assert.equal(surfaceScores(new ArrayBuffer(valid.byteLength+1)),0);
    for(const [index,value] of [[0,NaN],[size,Infinity],[header,-1],[header,0],[header,1.5],
        [header+1,-1],[header+1,321],[header+1,2],[header+2,NaN],[header+2,-2],
        [header+2,512*512],[header+3,1.5],[header+4,-1],[header+4,Infinity]]){
        const broken=valid.slice();
        broken[index]=value;
        assert.equal(surfaceScores(broken.buffer),0);
    }
    assert.equal(surfaceScores(request(Array(97).fill(center),[]).buffer),0);
    assert.equal(surfaceScores(request([center],Array(321).fill(center)).buffer),0);

    // Pass each feature through a single positive channel. This catches
    // changes even when the trained network would clamp the final score.
    function checkFeatures(sites,history){
        const expected=measures(sites,history,true);
        for(let k=0;k<62;k++){
            const input=request(sites,history);
            input[k]=1;
            input[48*63]=1;
            input[48*63+24*49]=1;
            assert.equal(surfaceScores(input.buffer),sites.length);
            for(let i=0;i<sites.length;i++)if(sites[i]!=null)
                assert.equal(input[header+2+i],expected[i][k],`field ${k}, card ${i}`);
        }
    }
    checkFeatures([...sites,center,center+4,null,center-512*8-8,center+7,0,512*512-1],picks);
    const lattice=i=>4*(i%22+512*Math.floor(i/22));
    // Exercise the largest connected component and the last log entry.
    checkFeatures(Array.from({length:96},(_,i)=>lattice(320+i)),
        Array.from({length:320},(_,i)=>lattice(i)));
    checkFeatures([center,center+4,center-8],Array(320).fill(center));
    let seed=61123;
    const rnd=n=>((seed=(Math.imul(seed,1664525)+1013904223)>>>0)>>>8)%n;
    for(let step=0;step<36;step++){
        const points=Array.from({length:1+rnd(96)},()=>rnd(6)?lattice(rnd(184)):null);
        checkFeatures(points,Array.from({length:rnd(240)},()=>lattice(rnd(160))+rnd(2)));
    }
    let calls=0;
    for(const n of [1,2,4,12,18,23,27,36,72,96,97]){
        const board=Array.from({length:n},(_,i)=>({
            ...tile((i%13)*40,Math.floor(i/13)*40,i%15+1),reserve:i%19===5,blind:i%11===1
        }));
        const history=Array.from({length:n+7},(_,i)=>round.site(board[i*13%n]));
        const expected=surfacePressure(board,round.site,history,true);
        globalThis.surfaceScores=buffer=>{
            calls++;
            const count=surfaceScores(buffer);
            assert.equal(count,n);
            return count;
        };
        assert.deepEqual(surfacePressure(board,round.site,history,true),expected);
        assert.deepEqual(score(false),original);
        delete globalThis.surfaceScores;
    }
    assert.equal(calls,10);
    globalThis.surfaceScores=()=>0;
    assert.deepEqual(score(true),normal);
    const long=Array(321).fill(center);
    delete globalThis.surfaceScores;
    const fallback=surfacePressure(cards,round.site,long,true);
    globalThis.surfaceScores=()=>{throw Error('Oversized request');};
    assert.deepEqual(surfacePressure(cards,round.site,long,true),fallback);
    delete globalThis.surfaceScores;
}
console.log('Surface estimates, history blending and reserve checks passed.');
