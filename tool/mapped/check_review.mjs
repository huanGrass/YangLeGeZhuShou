import assert from 'node:assert/strict';
import {layoutKey,needsReview,ordinaryPlan,preferVisibleMatch,review,reviewLastMove} from '../../policy/template_review.mjs';
import {knownClears,protect} from '../../policy/tray_routes.mjs';
import {HintSession} from '../../policy/screen_hint_session.mjs';
import {TemplateRound} from '../../policy/screen_template.mjs';
import {prepareShape} from '../../policy/gold_open_play.mjs';
import {profiles} from '../../policy/review_profiles.mjs';
import {chooseReview} from './choose_review.mjs';
import {calibrationSlots,describe} from './calibrate.mjs';

const sequence=Array.from({length:24},(_,i)=>[i,0,i===4?2:1]);
const blockers=sequence.map((_,i)=>i?[i-1]:[]);
const shape=prepareShape({sequence,blockers});
const slots=sequence.map(([x,y,k],i)=>[5+10*x,y,k===2,blockers[i]]);
const layout=layoutKey(slots,80);
assert.ok(layout);
assert.equal(layout,layoutKey(slots.map(([x,y,b,p])=>[17+x*.51,3+y*.51,b,p]),41));
for(const change of [s=>s[0][0]+=.4,s=>s[0][2]=true,s=>s[2][3]=[],s=>s[0][1]+=10]){
    const copy=structuredClone(slots);
    change(copy);
    assert.notEqual(layoutKey(copy,80),layout);
}
function session(plan,key=layout){
    const memory={shape,live:new Uint8Array(24).fill(1),slots:new Map([[1,0],[2,1]])};
    return {round:{slots},base:{memory},pitch:80,mappedOrdinary:true,columns:new Map(),
        totals:new Uint8Array(18),faces:new Map(),reviewV1:{plan,layout:key}};
}
for(const plan of ['regular','late','pressure','pressureFast','rescue'])assert.equal(ordinaryPlan(session(plan)),plan);
assert.equal(ordinaryPlan(session('pressureFast','stale')),'regular');
for(const plan of ['opening','twin','random',null])assert.equal(ordinaryPlan(session(plan)),'regular');
assert.equal(ordinaryPlan(session('pressure','stale')),'regular');
const archive=sequence.map(([x,y,k],i)=>[x,y,sequence.length-i,k]);
const geometry=()=>({slots:structuredClone(slots)});
assert.equal(describe(archive,geometry).baseline,'regular');
assert.ok(describe(archive,geometry).plans.includes('pressureFast'));
{
    const grid=Array.from({length:45},(_,i)=>[8*(i%10),8*Math.floor(i/10),Number(i===3)]);
    const compact={mode:'ordinary',slots:grid,quotas:Array.from({length:15},()=>[3,0])};
    const legacy={mode:'ordinary',slots:grid.map(([x,y,b],i)=>[x,y,45-i,b+1]),
        counts:Array(15).fill(3),colorSlots:[],lightningSlots:[]};
    assert.deepEqual(calibrationSlots(compact,2),calibrationSlots(legacy,1));
    assert.equal(calibrationSlots({...compact,mode:'color'},2),null);
    assert.equal(calibrationSlots({...compact,quotas:[[45,0]]},2),null);
    assert.throws(()=>calibrationSlots({...compact,lightning:{}},2));
}
assert.ok(!profiles.has(layout));
profiles.set(layout,'rescue');
try{
    assert.equal(describe(archive,geometry).baseline,'rescue');
    const local=session('pressure');
    delete local.reviewV1;
    assert.equal(ordinaryPlan(local),'rescue');
    assert.equal(ordinaryPlan(session('pressure','stale')),'rescue');
    assert.equal(ordinaryPlan(session('twin')),'rescue');
    assert.equal(ordinaryPlan(session('regular')),'regular');
}finally{profiles.delete(layout);}
const cached=session('late');
assert.equal(ordinaryPlan(cached),'late');
cached.reviewV1.plan='pressure';
assert.equal(ordinaryPlan(cached),'late');

// The tray gains one 11, but picking the top reserve copy over another
// 11 leaves the screen ambiguous. The last blind tile visibly disappears.
{
    const pitch=80;
    const cards=[11,3,2,11].map((face,i)=>({
        face,x:80*i,y:i===3?320:80,reserve:i===3,blind:i===0,parents:[]
    }));
    const slots=cards.slice(0,3).map(c=>[c.x,c.y,c.blind,[]]);
    for(let i=0;i<6;i++)slots.push([80*i,160,false,[]]);
    const round=new TemplateRound(slots,pitch);
    for(let i=3;i<9;i++)round.taken.add(i);
    const input={pitch,cards,tray:[3,3,2,2],items:{undo:true,shuffle:true}};
    const hint=new HintSession(input,{round});
    hint.frame=hint.project(input);
    const player=hint.session;
    player.mappedOrdinary=true;
    player.base.memory.live.fill(0,3);
    player.columns.set(3,[{id:-1,face:11},{id:-4,face:11}]);
    const {v}=player.observe(hint.frame.view);
    const pick=preferVisibleMatch(player,v,{action:-4});
    assert.equal(pick,1);
    assert.equal(knownClears(v,player.base.memory,pick,1),1);
    const after={...input,tray:[...input.tray,11]};
    assert.equal(hint.transition(after),null);
    const step=hint.transition({...after,cards:cards.slice(1)});
    assert.equal(step.card.value.slot,pick-1);
    assert.deepEqual(step.hand,after.tray);
}

// A two-layer blind pile may show the same symbol on the next layer.
// It can still provide a visible 1/8 tile slide. A stationary frame must
// remain ambiguous even after we suggested the moving source.
{
    const pitch=80;
    const slots=[[80,80,true,[]],[200,80,false,[]],[320,80,false,[]],[90,80,true,[0]]];
    const cards=[11,3,2,11].map((face,i)=>({
        face,x:i===3?0:slots[i][0],y:i===3?320:80,reserve:i===3,blind:i===0,parents:[]
    }));
    for(let i=0;i<5;i++)slots.push([80*i,160,false,[]]);
    const round=new TemplateRound(slots,pitch);
    for(let i=4;i<9;i++)round.taken.add(i);
    const input={pitch,cards,tray:[3,3,2],items:{undo:true,shuffle:true}};
    const hint=new HintSession(input,{round});
    hint.frame=hint.project(input);
    const s=hint.session;
    s.mappedOrdinary=true;
    s.base.memory.live.fill(0,4);
    s.columns.set(0,[{id:-1,face:11},{id:-4,face:11}]);
    const {v}=s.observe(hint.frame.view);
    const pick=(extra={})=>preferVisibleMatch(s,v,{action:-4,...extra});
    assert.equal(pick(),1);
    const after={...input,tray:[...input.tray,11]};
    assert.equal(hint.transition(after),null);
    for(const face of [11,8]){
        const step=hint.transition({...after,cards:[{...cards[0],face,x:90},...cards.slice(1)]});
        assert.equal(step.card.value.slot,0);
        assert.deepEqual(step.hand,after.tray);
    }
    assert.equal(pick({checked:true,routes:new Map([[-4,0],[1,1]]),hidden:0}),-4);
    slots[3][0]=80;
    assert.equal(pick(),-4);
    slots[3][1]=70;
    assert.equal(pick(),1);
    slots[3][3].push(2);
    assert.equal(pick(),-4);
    slots[3][3].pop();
    slots[3][2]=false;
    assert.equal(pick(),-4);
}

// Preserve the choice for incomplete columns, covered or undone tiles
// and unverified maps. Input order must not affect the new choice.
{
    const s=session('regular'),m=s.base.memory;
    m.shape=prepareShape({sequence:[[1,0,2],[2,0,2],[3,0,2],[4,0,2]],blockers:[[],[],[],[1]]});
    m.slots=new Map([[1,0],[2,1],[3,2],[4,3]]);
    m.live=new Uint8Array([1,1,1,1]);
    const top={id:-4,face:11,ready:true,reserve:true,parents:[]};
    const under={id:-1,face:11,ready:false,reserve:true,parents:[-4]};
    const leaf={id:1,face:11,ready:true,blind:true};
    const stack={...leaf,id:2},other={...leaf,id:3};
    const view={tray:[10,10,9,13],cards:[top,stack,leaf,under]};
    const original=structuredClone(view);
    assert.equal(preferVisibleMatch(s,view,{action:-4}),1);
    // A late tray check can reroute an unrelated initial choice to the
    // indistinguishable reserve top. Only an equally safe exit may replace it.
    const forced=protect({...view,items:{}},m,99,[9,2,1,null]);
    assert.equal(forced.action,-4);
    assert.equal(forced.changed,true);
    assert.equal(forced.hidden,0);
    assert.equal(preferVisibleMatch(s,view,forced),1);
    assert.equal(preferVisibleMatch(s,view,{...forced,routes:new Map([[-4,0],[1,1]])}),-4);
    assert.equal(preferVisibleMatch(s,view,{action:-4,checked:true,risk:'probe'}),-4);
    const tied=protect({...view,items:{},cards:[top,leaf,under]},m,99,[9,1,null]);
    assert.equal(tied.action,-4);
    assert.equal(tied.hidden,1);
    assert.equal(preferVisibleMatch(s,view,tied),1);
    assert.equal(knownClears(view,m,-4,1),1);
    assert.equal(knownClears(view,m,1,1),1);
    assert.equal(preferVisibleMatch(s,{...view,cards:[other,...view.cards]},{action:-4}),1);
    for(const pick of ['undo',null,1,-1])assert.equal(preferVisibleMatch(s,view,{action:pick}),pick);
    for(const changes of [{legacyBatch:true},{replayingPick:true},{mappedOrdinary:false}])
        assert.equal(preferVisibleMatch({...s,...changes},view,{action:-4}),-4);
    for(const cards of [
        [top,stack,under],[top,leaf],[top,leaf,{...under,face:12}],
        [top,leaf,{...under,parents:[-2]}],[top,{...leaf,ready:false},under],
        [top,{...leaf,forecast:true},under],[top,{...leaf,face:4},under],
    ])assert.equal(preferVisibleMatch(s,{...view,cards},{action:-4}),-4);
    assert.equal(preferVisibleMatch(s,{...view,lastUndo:1},{action:-4}),-4);
    m.live[0]=0;
    assert.equal(preferVisibleMatch(s,view,{action:-4}),-4);
    assert.deepEqual(view,original);
}

const cards=[{id:1,ready:true,face:2},{id:2,ready:true,face:4}];
const v={active:102,tray:[1,2,3,4,5],items:{move_out:true,revive:true},cards};
const used={...v,items:{...v.items,revive:false}};
const before=structuredClone(used);
let calls=0,states=[],compact=[];
globalThis.templatePick=(_,state)=>{
    const words=new Int32Array(state);
    calls++;states.push(words[59]);compact.push(words[60]);return -1;
};
try{
    assert.equal(review(cached,v,1),1);
    assert.equal(review(cached,used,1),1);
    assert.equal(review(cached,used,1),1);
    assert.equal(calls,2);
    assert.equal(review(cached,{...used,active:168},1),1);
    assert.equal(review(session('pressure'),v,1),1);
    assert.equal(review(session('pressure'),{...used,tray:[1,2,2,4]},1),1);
    assert.equal(review({...cached,mappedOrdinary:false},used,1),1);
    assert.equal(review(cached,used,'revive'),'revive');
    assert.deepEqual(states,[0,1,0,1,0]);
    const rescue=session('rescue');
    assert.equal(review(rescue,v,1),1);
    assert.equal(review(rescue,used,1),1);
    assert.equal(review(rescue,used,'move_out'),'move_out');
    const last={...used,items:{move_out:false,shuffle:true,revive:false}};
    assert.equal(review(rescue,last,1),1);
    assert.equal(review(rescue,{...last,active:18},1),1);
    assert.deepEqual(states.slice(5),[0,0,1,1,0]);
    assert.ok(compact.every(x=>x===0));
    const fast=session('pressureFast');
    assert.equal(review(fast,v,1),1);
    assert.equal(review(fast,used,'move_out'),'move_out');
    assert.equal(review(fast,{...used,tray:[1,2,2,4]},1),1);
    assert.equal(review(fast,{...v,active:168},1),1);
    assert.equal(review(fast,used,1,true),1);
    assert.deepEqual(states.slice(-5),[1,1,0,0,2]);
    assert.deepEqual(compact.slice(-5),[1,1,0,0,0]);
    assert.deepEqual(used,before);
}finally{delete globalThis.templatePick;}

// Cross-check the allocation-free bit sets against direct counting.
for(const n of [3,4,5,6,7])for(const held of [0,1,2])for(const free of [0,1,2,3]){
    const tray=[...Array(held).fill(16),...Array.from({length:n-held},(_,i)=>i+1)];
    const cards=[...Array.from({length:free},()=>({face:16,ready:true})),
        {face:16,ready:true,forecast:true},{face:16,ready:false}];
    for(const left of [18,21,96,165,168]){
        const available=n>=4 && n<=6 && left>=21 && left<=165;
        const expect=available && !(held+free>=3 && 3-held<=7-n);
        assert.equal(needsReview({...v,tray,cards},left),expect);
    }
}
assert.equal(needsReview({...v,items:{undo:true}},60),false);
assert.equal(needsReview({...v,items:{undo:true},undo:0},60),true);

// Only the last transfer gets a second comparison. Keep both caches
// across repeated frames, even when the first review changes the pick.
const lastMove={...v,items:{move_out:true},tray:[1,3,5],active:60};
const requests=[];
let answer=0;
globalThis.templatePick=(_,buffer,output)=>{
    const state=new Int32Array(buffer);
    requests.push([state[59],state[6]]);
    const values=new Float32Array(output);
    if(state[59]===2 && answer>=0) values[answer]=8;
    if(state[59]!==2) values.set([1,2]);
    return state[59]===2?answer:1;
};
try{
    const s=session('regular');
    for(let i=0;i<2;i++){
        const report={};
        const pick=review(s,lastMove,1,false,report);
        assert.equal(pick,2);
        assert.deepEqual(report.scores,[1,2]);
        assert.equal(reviewLastMove(s,lastMove,pick,report),1);
        assert.deepEqual(report.scores,[8,null]);
    }
    assert.deepEqual(requests,[[0,0],[2,1]]);
    for(const item of ['revive','undo','shuffle']){
        const items={move_out:true,[item]:true};
        assert.equal(reviewLastMove(s,{...lastMove,items},2),2);
    }
    for(const change of [{active:18},{active:168},{items:{}},{tray:[1,3]},
        {tray:[1,2,3,4,5,6,7]},{tray:[4,4,5]}])
        assert.equal(reviewLastMove(s,{...lastMove,...change},2),2);
    for(const flags of [{mappedOrdinary:false,mappedColor:true},{mappedOrdinary:false,activeGold:true},
        {replayingPick:true},{legacyBatch:true}])
        assert.equal(reviewLastMove({...s,...flags},lastMove,2),2);
    assert.equal(requests.length,2);
    answer=-102;
    assert.equal(reviewLastMove(s,{...lastMove,active:21},2),2);
    assert.equal(reviewLastMove(s,{...lastMove,active:165,tray:[1,3,5,6]},2),'move_out');
    assert.equal(requests.length,4);

    // Both live blockers are needed to free tile 3. Choosing tile 4
    // first or spending the transfer would forfeit a guaranteed clear.
    const blocked=session('regular'),memory=blocked.base.memory;
    memory.slots=new Map([[1,0],[2,1],[3,2],[4,3]]);
    memory.shape=prepareShape({sequence:sequence.map(([x,y,t])=>[x+1,y,t]),
        blockers:sequence.map((_,i)=>i===2?[0,1]:[])});
    const deal={...lastMove,tray:[1,1,2,3],cards:[
        {id:1,face:4,ready:true},{id:2,face:5,ready:true},
        {id:3,face:1,ready:false},{id:4,face:6,ready:true}
    ]};
    assert.equal(knownClears(deal,memory,1,2),1);
    assert.equal(knownClears(deal,memory,4,1),0);
    assert.equal(reviewLastMove(blocked,deal,1),1);
    answer=3;
    const kept={scores:[10,4,null,7]};
    assert.equal(reviewLastMove(blocked,{...deal,active:63},1,kept),1);
    assert.deepEqual(kept.scores,[10,4,null,7]);
    assert.equal(knownClears({...deal,cards:deal.cards.filter(c=>c.id!==2)},memory,1,2),0);
    assert.equal(knownClears({...deal,lastUndo:1},memory,1,2),0);
    const reserve={...deal,cards:deal.cards.concat(
        {id:-1,ready:true,reserve:true,face:2},
        {id:-2,ready:false,reserve:true,face:2,parents:[-1]})};
    assert.equal(knownClears(reserve,memory,1,2),2);
    const before=requests.length;
    assert.equal(reviewLastMove(blocked,reserve,1),1);
    assert.equal(requests.length,before);
}finally{delete globalThis.templatePick;}

function sample(wins,cost=100){
    return wins.map((w,b)=>Array.from({length:64},(_,i)=>({
        id:64*b+i,left:i<w?0:15,checked:1,tape:[1],times:[cost]
    })));
}
const select=options=>chooseReview('regular',{regular:sample([30,30]),...options}).plan;
assert.equal(select({late:sample([35,40]),pressure:sample([40,42],124)}),'late');
assert.equal(select({late:sample([35,40]),pressure:sample([40,42],102)}),'pressure');
assert.equal(select({pressure:sample([40,42],124),pressureFast:sample([35,40],104)}),'pressureFast');
assert.equal(select({pressure:sample([40,42],105),pressureFast:sample([35,40],102)}),'pressure');
assert.equal(select({pressure:sample([40,42],124),pressureFast:sample([29,40],104)}),'regular');
assert.equal(select({late:sample([50,29])}),'regular');
assert.equal(select({late:sample([30,30])}),'regular');
assert.equal(select({late:sample([35,35],106)}),'regular');
assert.equal(select({late:sample([35,35]),rescue:sample([35,35],95)}),'rescue');
// A small lead in both batches may hide many reversals.
const noisy=sample([31,31]);
for(const batch of noisy)for(const [i,row] of batch.entries())row.left=i<33?15:0;
assert.equal(select({pressure:noisy}),'regular');
const duplicate=sample([30,30]);
duplicate[1][0].id=0;
assert.throws(()=>chooseReview('regular',{regular:duplicate}),/Overlapping/);
const slow=sample([45,45]);
for(const b of slow)for(const r of b.slice(0,4))r.times=[120];
assert.equal(select({late:slow}),'regular');
const unpaired=sample([32,36]);
unpaired[0].reverse();
assert.throws(()=>select({late:unpaired}),/paired/);
console.log('Layout matching, late decisions, cache, paired ranking and timing limits passed.');
