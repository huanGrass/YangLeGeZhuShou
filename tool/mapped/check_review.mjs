import assert from 'node:assert/strict';
import {layoutKey,needsReview,ordinaryPlan,preferVisibleMatch,review,reviewLastMove,reviewTray} from '../../policy/template_review.mjs';
import {knownClears,protect} from '../../policy/tray_routes.mjs';
import {HintSession} from '../../policy/screen_hint_session.mjs';
import {Remaining} from '../../policy/screen_structure.mjs';
import {TemplateRound} from '../../policy/screen_template.mjs';
import {prepareShape} from '../../policy/gold_open_play.mjs';
import {prepareWork} from '../../policy/supply_policy.mjs';
import {templateSupply,unseenLimits} from '../../policy/cloud_map.mjs';
import {remainingDeck} from '../../policy/gold_frontier.mjs';
import {compareExits} from '../../policy/supply_escape.mjs';
import {ColorPlan} from '../../policy/screen_color.mjs';
import {verifyProbe} from '../../policy/tray_forecast.mjs';
import {paidBoardSource} from '../../policy/pick_recovery.mjs';
import {planFixedBolts,retainedReserves,supplyGoldForShape} from '../../policy/screen_gold.mjs';
import {immediateReward} from '../../policy/lightning.mjs';
import {GoldMemory} from '../../policy/screen_gold_memory.mjs';
import {profiles} from '../../policy/review_profiles.mjs';
import {chooseReview} from './choose_review.mjs';
import {calibrationSlots,describe} from './calibrate.mjs';

const sequence=Array.from({length:24},(_,i)=>[i,0,i===4?2:1]);
const blockers=sequence.map((_,i)=>i?[i-1]:[]);
const shape=prepareShape({sequence,blockers});
{
    const bolt={id:2,face:17,ready:true,reserve:false,gold:2,parents:[]};
    const v={cards:[bolt,{id:1,face:6,ready:true}],lightningGoal:12,collected:11,tray:[1,2,3,4,5]};
    for(const pick of [null,'shuffle','undo','move_out'])assert.equal(immediateReward(v,pick),2);
    assert.equal(immediateReward(v,1),null);
    assert.equal(immediateReward({...v,tray:[1,2,3,4,5,7]},1),2);
    assert.equal(immediateReward({...v,tray:[1,2,3,4,6,6]},1),null);
    assert.equal(immediateReward(v,2),null);
    for(const changes of [{gold:0},{gold:5},{gold:1.5},{reserve:true},{forecast:true},
        {face:3},{ready:false,parents:[1]}])
        assert.equal(immediateReward({...v,cards:[{...bolt,...changes}]},null),null);
    for(const changes of [{lastUndo:2},{collected:10},{collected:12},{tray:[1,2,3,4,5,6,7]}])
        assert.equal(immediateReward({...v,...changes},null),null);
    const room={...v,tray:[1,2,3]};
    assert.equal(immediateReward(room,1),null);
    const urgent={...room,cards:[{...bolt,gold:1},room.cards[1]]};
    assert.equal(immediateReward(urgent,1),2);
    assert.equal(immediateReward(urgent,1,1),null);
    assert.equal(immediateReward(urgent,null,1),2);
    assert.equal(immediateReward(urgent,1,3),2);
}
{
    const planner={memory:{shape,paid:false},decide:()=>null};
    const timers={take:0,miss:0,urgent:{take:4,miss:12}};
    const approach={hidden:2,guard:31,saveUndo:false};
    const gold=supplyGoldForShape(shape,{timers,approach},[],null,planner);
    const v={active:144,collected:9,lightningGoal:12,items:{revive:true,move_out:true},cards:[],tray:[]};
    for(const [changes,close] of [[{},false],[{active:135},true],[{items:{}},true],
        [{active:120,collected:8},false],[{active:120,collected:10},true],
        [{active:120,lightningGoal:10},false],[{active:120,collected:12},false]]){
        gold.decide({...v,...changes});
        assert.equal(planner.options.clock,close?timers.urgent:timers);
        assert.equal(planner.options.hidden,close?2:undefined);
        assert.equal(planner.options.saveUndo,close?false:undefined);
    }
    planner.memory.paid=true;
    gold.decide({...v,active:120});
    assert.equal(planner.options.hidden,undefined);
    assert.equal(planner.options.clock,undefined);
}
{
    const memory={shape:prepareWork({...shape}),partial:true,slots:new Map(),pressure:v=>v.cards.map(()=>1)};
    const route=supplyGoldForShape(shape,{chase:{need:1}},[],null,{memory,decide:()=>null});
    const v={tray:[],items:{},collected:11,lightningGoal:12,
        cards:[{id:3,ready:true,face:17,gold:1,parents:[]}]};
    assert.equal(route.decide(v),3);
    assert.equal(route.rewardStart,3);
    route.decide({...v,cards:[]});
    assert.equal(route.rewardStart,null);
}
{
    // With five singles a new timer could still pay out on pick seven.
    // Only the first tile can expose an unknown card in one click.
    const graph=prepareWork(prepareShape({sequence:[[1,0,1],[2,0,1],[3,0,1]],blockers:[[],[],[0]]}));
    const memory={shape:graph,live:[1,1,1],slots:new Map([[1,0],[2,1],[3,2]])};
    const gold=new GoldMemory({slots:graph.sequence},90);
    const cards=[1,2].map(id=>({id,ready:true,face:5+id,parents:[]}));
    const v={tray:[1,2,3,4,5],items:{},lightningGoal:12,collected:11,cards};
    gold.observe(v,[0,1]);
    assert.equal(gold.lastChance(v,memory),1);
    assert.equal(gold.lastChance({...v,collected:10},memory),null);
    assert.equal(gold.lastChance({...v,lightningGoal:10,collected:9},memory),null);
    assert.equal(gold.lastChance({...v,collected:8,tray:[1,1,2,3,4]},memory),null);
    assert.equal(gold.lastChance({...v,lastUndo:1},memory),null);
    assert.equal(gold.lastChance({...v,items:{revive:true}},memory),null);
    assert.equal(gold.lastChance({...v,tray:[...v.tray,6]},memory),null);
    assert.equal(gold.lastChance({...v,cards:[...cards,{id:3,ready:false,face:8,parents:[1]}]},memory),null);
}
{
    const memory={shape:prepareShape({
        sequence:[[1,0,1],[2,0,1],[3,0,1],[4,0,1]],
        blockers:[[],[],[0,1],[2]]
    }),live:Uint8Array.of(1,1,1,1),slots:new Map([[1,0],[2,1],[3,2],[4,3]])};
    const session={base:{memory},complete:true,lightningGoal:12,supply:{lightning:{fixed:[2]}}};
    const a={id:1,face:3,ready:true,parents:[]}, b={...a,id:2};
    const v={items:{shuffle:1},cards:[a,b],collected:10};
    const plan=planFixedBolts(v,session);
    assert.equal(plan.cards.length,3);
    assert.deepEqual(plan.cards[2],{id:3,face:17,parents:[1,2],ready:false,gold:0,
        reserve:false,blind:false,forecast:true});
    assert.equal(plan.collected,10);
    assert.deepEqual(v.cards,[a,b]);
    assert.equal(planFixedBolts(plan,session),plan);
    for(const changes of [{complete:false},{lightningGoal:10},{remaining:{}},{supply:null}])
        assert.equal(planFixedBolts(v,{...session,...changes}),v);
    for(const changes of [{items:{shuffle:0}},{lastUndo:3},{cards:[a]},
        {cards:[a,{...b,face:0}]},{cards:[a,b,{id:3,face:4}]}]){
        const view={...v,...changes};
        assert.equal(planFixedBolts(view,session),view);
    }
    memory.live[1]=0;
    assert.deepEqual(planFixedBolts({...v,cards:[a]},session).cards[1].parents,[1]);
    memory.live[0]=0;
    assert.equal(planFixedBolts(v,session),v);
}
{
    // The reward removed the middle of a pile. The top still covers
    // one tile. A visible reserve counts toward the exact endgame.
    const stack=prepareWork(prepareShape({
        sequence:[[0,0,1],[1,0,1],[2,0,1]],blockers:[[],[0],[0,1]]
    }));
    const remaining=Object.assign(Object.create(Remaining.prototype),{
        template:true,total:6,shape:stack,live:Uint8Array.of(1,0,1),
        locate:c=>c.x,buckets:new Map([[0,[0]],[2,[2]]])
    });
    const cards=[{x:0,id:1,parents:[],ready:true},{x:2,id:2,parents:[1]},
        {id:3,reserve:true,parents:[],ready:true}];
    const memory={pressure:()=>[0,0,0]};
    const v={cards,tray:[]};
    const observe=cleared=>remaining.observe({base:{memory},cleared},{cards},{v,index:[0,1,-1]});
    observe(0);
    assert.equal(v.active,6);
    assert.equal(memory.liveWork[0],1);
    assert.equal(stack.work[0],2);
    observe(3);
    assert.equal(v.active,3);
    remaining.template=false;
    observe(3);
    assert(v.active>3);
}
{
    // Symbol 13 and symbol 4 rotate. The cloud has one exclusive symbol
    // but cannot tell us which number it has on this device.
    const colors=new ColorPlan([1,2,3,4,5,6],true);
    const supply={quotas:[[3,3],[9,3],...Array.from({length:14},()=>[9,0])]};
    const cleared=new Uint16Array(18);
    const memory={live:new Uint8Array(7).fill(1),
        slots:new Map([[1,0],[2,1],[3,2],[4,3]]),shape:{below:[[1],[],[],[],[],[],[]]}};
    const v={active:138,tray:[],cards:[
        {id:1,ready:true,face:7},{id:2,ready:false,face:13},
        {id:3,ready:true,face:4},{id:4,ready:true,face:13}
    ]};
    const rank=()=>colors.rotatingPriority(v,cleared,supply,memory);
    assert.equal(rank(),null);
    cleared[4]=3;
    assert.equal(colors.rotatingPriority(v,cleared),null);
    assert.equal(rank()[0],12);
    assert.equal(rank()[1],undefined);
    assert.equal(rank()[2],-5);
    assert.equal(rank()[3],105);
    // Previously observed membership survives a redraw. Seeing only
    // one of the two symbols for the first time is insufficient.
    v.cards.splice(2,1);
    assert.equal(rank(),null);
    colors.shown=1<<4;
    assert.equal(rank()[2],105);
    colors.remaining--;
    colors.taken[13]=1;
    v.cards.push({id:9,reserve:true,face:13,ready:false});
    assert.equal(rank()[0],24);
    assert.equal(rank()[2],150);
    assert.equal(rank()[3],undefined);
    v.cards.pop();
    v.tray=[13];
    v.cards[1].ready=true;
    memory.live[0]=0;
    // Both needed tiles can be taken now. Leave their order to the
    // ordinary clear search.
    assert.equal(rank(),null);
    v.cards[1].ready=false;
    colors.taken[13]=2;
    colors.remaining--;
    v.tray=[13,13];
    assert.equal(rank(),null);
    colors.shown|=1<<8;
    assert.equal(rank(),null);
}
{
    const board={x:240,y:240,parents:[],reserve:false,face:4};
    const reserve={x:80,y:1000,parents:[],reserve:true,face:4};
    const items={move_out:0,revive:0,undo:1,shuffle:0};
    const view={pitch:80,cards:[board,reserve],tray:[],items};
    const input={...view,tray:[4]};
    const columns=new Map([[1,[{face:4}]]]),taken=[];
    const remaining={template:true,total:6,copiesAt:()=>2};
    const session={pitch:80,activeGold:true,remaining,columns,items,cleared:0,goldMap:{taken}};
    const game={paid:true,session,frame:{view},project:now=>({view:now})};
    // A single observed reserve card may still conceal an equal copy.
    // Only a confirmed earlier pick in the same column excludes that.
    assert.equal(paidBoardSource(game,input),null);
    taken.push({...reserve,x:0});
    assert.equal(paidBoardSource(game,input),null);
    taken.push({...reserve,face:7});
    assert.equal(paidBoardSource(game,input).card.value,board);
    taken.pop();
    assert.equal(paidBoardSource(game,input),null);
    // The remaining three cards are one board card and a known pair
    // in reserve. There need not be another hidden board card.
    remaining.total=3;
    remaining.copiesAt=()=>1;
    columns.set(1,[{face:4},{face:4}]);
    assert.equal(paidBoardSource(game,input).card.value,reserve);
    columns.set(1,[{face:4},{face:3}]);
    assert.equal(paidBoardSource(game,input),null);
    columns.set(1,[{face:4},{face:4}]);
    remaining.copiesAt=()=>2;
    assert.equal(paidBoardSource(game,input),null);
}
{
    // A payout removes the corner of a blind pile. The same symbol
    // reappears 1/8 of a tile to the side and 1/8 of a tile above.
    const top={x:40,y:10,face:5,blind:true,parents:[]};
    const next={...top,x:50,y:0};
    const anchors=[{x:200,y:100,face:3,parents:[]},{x:280,y:100,face:4,parents:[]}];
    const view={pitch:80,cards:[top,...anchors],tray:[],items:{undo:1}};
    const input={...view,tray:[5],cards:[...anchors,next]};
    const taken=[],unpicked=[[40,10,true],[40,0,true],[50,0,true]];
    const remaining=Object.assign(Object.create(Remaining.prototype),{template:true,unpicked,paidAt:0});
    const session={pitch:80,remaining,goldMap:{after:true,taken}};
    const hint=Object.assign(Object.create(HintSession.prototype),{
        paid:true,session,frame:{view},project:now=>({view:now})
    });
    const turn=(now=input)=>hint.mappedStack(now,top,'moving');
    assert.equal(turn().view,input);
    assert.equal(remaining.uniqueBlind(session,top,next),false);
    assert.equal(remaining.uniqueBlind(session,top,{...top,x:41}),true);
    assert.equal(turn({...input,cards:[anchors[0],{...anchors[1],x:285},next]}),null);
    assert.equal(turn({...input,spent:['shuffle']}),null);
    assert.equal(turn({...input,cards:[...anchors,{...next,x:56}]}),null);
    taken.push(top);
    assert.equal(turn(),null);
    taken.pop();
    for(const extra of [[50,10,true],[40,0,true],[50,0,false]]){
        unpicked.push(extra);
        assert.equal(turn(),null);
        unpicked.pop();
    }
    const corner=unpicked.splice(1,1)[0];
    assert.equal(turn(),null);
    unpicked.push(corner);
    assert.equal(turn(),null);
}
{
    const supply={quotas:[[12,0],[15,0],[18,0]],lightning:{fixed:[1,2,3],random:12,goal:10}};
    const totals=new Uint8Array(18),groups=new Set([8,7,17]);
    totals[7]=9;
    totals[8]=6;
    totals[17]=9;
    const columns=new Map([[0,[{face:8},{face:8}]],[1,[{face:7},{face:17}]]]);
    const example={supply,columns,totals,cleared:24};
    const old={tray:[7,8,17],cards:[]};
    const saved=(cards=[],s=example)=>retainedReserves(s,old,{cards},groups);
    // Even if 8 came from the smallest quota, enough copies existed
    // on the board to finish its triple without either stored copy.
    assert.deepEqual(saved(),new Set([8,17]));
    const tile={parents:[],face:7};
    assert.deepEqual(saved([tile]),groups);
    for(const change of [{reserve:true},{forecast:true},{parents:[3]}])
        assert.ok(!saved([{...tile,...change}]).has(7));
    assert.equal(saved([tile],{...example,cleared:27}).size,0);
    assert.equal(saved([tile],{...example,supply:null}).size,0);
    assert.equal(retainedReserves(example,old,{cards:[tile]},new Set()).size,0);
    // The same reserve top must not count twice. A second board tile
    // raises the observed count of symbol 7 to 13, ruling out a quota of 12.
    old.cards=[tile,{...tile,reserve:true}];
    assert.ok(!saved().has(7));
    old.cards=[tile,tile];
    assert.ok(saved().has(7));
    old.cards=Array(8).fill(tile);
    assert.equal(saved().size,0);
    old.cards=[];
    columns.set(2,[{face:8},{face:8}]);
    assert.ok(!saved().has(8));
    columns.set(2,[null]);
    assert.equal(saved().size,0);
}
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
{
    const supply={quotas:[[3,0],[6,0],[3,0]]};
    const cleared=new Uint16Array(18);
    cleared[14]=3;
    const view={tray:[2],cards:[{face:9},{face:0},{face:14}],active:9};
    const limit=unseenLimits(view,cleared,supply);
    assert.deepEqual([limit[2],limit[9],limit[14],limit[1]],[2,2,2,0]);
    assert.equal(unseenLimits({...view,active:12},cleared,supply),null);
    const open=unseenLimits({...view,tray:[]},cleared,supply);
    assert.deepEqual([open[14],open[9],open[6],open[15]],[2,2,3,3]);
    const tied=unseenLimits({...view,cards:[{face:9},{face:14,forecast:true}]},cleared,supply);
    assert.deepEqual([tied[14],tied[2],tied[9],tied[3]],[3,5,5,0]);
    assert.equal(unseenLimits({...view,tray:[2,1]},cleared,supply),null);
    assert.equal(unseenLimits(view,cleared,{quotas:[[3,0],[6,3],[3,0]]}),null);
    const all=unseenLimits({tray:[],cards:[],active:48},[],
        {quotas:Array.from({length:16},()=>[3,0])});
    assert.deepEqual([...all.slice(1,17)],Array(16).fill(3));
}
{
    // Two visible copies versus one. For quotas 6 and 3 the unseen
    // multiplicities have weights 1/(4!2!) and 1/(1!5!), a 5:2 ratio.
    const seen=new Int16Array(18),cleared=new Uint16Array(18);
    seen[15]=2;
    seen[9]=1;
    const supply={quotas:[[3,0],[6,0]]};
    const deck=remainingDeck(9,seen,cleared,supply);
    const values=Array.from({length:700},(_,i)=>deck(()=>(i+.5)/700));
    assert.equal(values.filter(b=>b[15]===4 && b[9]===2).length,500);
    assert.equal(values.filter(b=>b[15]===1 && b[9]===5).length,200);
    for(const bag of values)assert.equal(bag.reduce((a,b)=>a+b,0),6);
    assert.equal(remainingDeck(9,seen,cleared,{quotas:[[3,3],[6,0]]}),undefined);
    assert.equal(remainingDeck(6,seen,cleared,supply),undefined);
    cleared[15]=3;
    const forced=remainingDeck(6,seen,cleared,supply);
    for(const draw of [0,.5,.999])assert.equal(forced(()=>draw)[15],1);
    // Account for known removals after payout. Bolts cannot take a
    // regular quota or be assigned to a new, unseen regular symbol.
    const gold={...supply,lightning:{fixed:[1,2],random:10,goal:10}};
    seen[17]=1;
    cleared[17]=9;
    const paid=remainingDeck(9,seen,cleared,gold)(()=>.85);
    assert.deepEqual([paid[15],paid[9],paid[17]],[1,2,2]);
    seen[17]=4;
    assert.equal(remainingDeck(9,seen,cleared,gold),undefined);
    seen[17]=0;
    seen[1]=1;
    cleared[17]=0;
    assert.equal(remainingDeck(6,seen,cleared,supply),undefined);
}
{
    // Three vertical piles after payout. The extra triple must be one
    // of the four observed symbols. With a shuffle available the final
    // pick-only check should still use its broad set of possible draws.
    const supply={quotas:[[3,0],[3,0],[3,0],[6,0]],lightning:{fixed:[],random:12,goal:10}};
    const cleared=new Uint16Array(18);
    cleared[17]=12;
    const cards=[2,3,4].map((face,i)=>({id:i+1,face,ready:true,parents:[]}));
    const live=Array(11).fill(1);
    const memory={paid:true,live,slots:new Map(cards.map((c,i)=>[c.id,i])),
        shape:{blockers:live.map((_,i)=>i<3?[]:[i-3])}};
    function exit(shuffle,counts){
        const v={active:15,tray:[1,2,3,4],cards,items:{shuffle}};
        const result={action:1};
        compareExits(v,memory,result,[3,2,1],counts,cleared);
        return result.action;
    }
    assert.equal(exit(false,null),2);
    assert.equal(exit(false,supply),1);
    assert.equal(exit(true,supply),2);
    cards[0].forecast=true;
    assert.equal(exit(false,supply),2);
}
{
    // Exhaust the assignments for a small uneven deck. Include a symbol
    // absent from the deal, quota ties and contradictory observations.
    function permutations(a){
        return a.length ? a.flatMap((f,i)=>permutations(a.filter((_,j)=>i!==j))
            .map(tail=>[f,...tail])) : [[]];
    }
    for(const capacities of [[9,6,3,0],[6,3,6,0]]){
        const choices=permutations(capacities);
        const supply={quotas:capacities.filter(Boolean).map(n=>[n,0])};
        const active=capacities.reduce((a,b)=>a+b);
        for(let code=0;code<4096;code++){
            const seen=capacities.map((_,i)=>[0,1,3,4,6,7,9,10][(code>>3*i)&7]);
            const cards=seen.flatMap((n,i)=>Array(n).fill({face:i+1}));
            const got=unseenLimits({active,cards,tray:[]},[],supply);
            const valid=choices.filter(count=>seen.every((n,i)=>n<=count[i]));
            if(!valid.length)assert.equal(got,null);
            else assert.deepEqual([...got.slice(1,5)],
                seen.map((n,i)=>Math.max(...valid.map(count=>count[i]))-n));
        }
    }
}
{
    // One pair is waiting on a known tile under both tops. Unknown cards
    // cannot contain a seventh copy. Only the other top can make a new pair.
    const view={active:27,tray:[1,1,2,3,4],cards:[
        {id:1,face:5,ready:true},{id:2,face:2,ready:true},{id:3,face:1,ready:false}
    ]};
    const sequence=Array.from({length:22},(_,i)=>[i+1]);
    const parents=sequence.map((_,i)=>i<2?[]:i===2?[0,1]:[i%2]);
    const memory={shape:{sequence,parents},live:sequence.map(()=>true),
        slots:new Map(sequence.map(([id],i)=>[id,i]))};
    const supply={quotas:Array.from({length:5},()=>[6,0])};
    const result={action:1,checked:true,risk:'probe'};
    verifyProbe(view,memory,result,[100,0]);
    assert.equal(result.action,1);
    verifyProbe(view,memory,result,[100,0],null,supply,[0,3]);
    assert.equal(result.action,2);
    verifyProbe({...view,lastUndo:2},memory,result,[100,0],null,supply,[0,3]);
    assert.equal(result.action,null);
}
{
    const s=session('regular');
    s.complete=true;
    const lightning={fixed:[1,2],random:10,goal:10};
    const original={supply:{quotas:[[6,0],[6,0]],lightning},
        cloud:{mode:'gold',lightningAllowance:2}};
    s.supply=templateSupply(original,24);
    assert.equal(s.supply,original.supply);
    const withGoal=goal=>templateSupply({
        supply:{...s.supply,lightning:{...lightning,goal}},
        cloud:{mode:'gold',lightningAllowance:12-goal}
    },24);
    assert.equal(withGoal(12).lightning.goal,12);
    for(const goal of [0,-1,12.5,13,'12'])assert.equal(withGoal(goal),null);
    for(const fixed of [[1,1],[-1,2],[0,24],[1],null])
        assert.equal(templateSupply({...original,
            supply:{...s.supply,lightning:{...lightning,fixed}}},24),null);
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

// A blind pair at one site can stay visually unchanged just like the
// reserve. Preserve the tray guard and do not assume the buried face.
{
    const slots=[[0,0,true,[]],[0,0,true,[0]],[80,0,false,[]]];
    const memory={slots:new Map([[1,0],[3,2]]),live:[1,1,1],shape:{children:[[1],[],[]]}};
    const s={mappedOrdinary:true,round:{slots},base:{memory},totals:new Uint16Array(18)};
    const blind={id:1,face:11,ready:true,blind:true};
    const reserve={id:-2,face:11,ready:true,reserve:true};
    const lower={id:-1,face:11,ready:false,reserve:true,parents:[-2]};
    const plain={id:3,face:11,ready:true};
    const v={cards:[blind,reserve,plain],active:9,tray:[]};
    const choice={action:1};
    const checked={...choice,checked:true,hidden:0,routes:new Map([[1,0],[3,1],[-2,0]])};
    assert.equal(preferVisibleMatch(s,v,choice),3);
    assert.equal(preferVisibleMatch(s,v,checked),-2);
    assert.equal(preferVisibleMatch(s,{...v,lastUndo:-2},checked),1);
    assert.equal(preferVisibleMatch(s,{...v,cards:[blind,plain]},choice),1);
    assert.equal(preferVisibleMatch(s,{...v,cards:[blind,reserve,lower]},choice),1);
    assert.equal(preferVisibleMatch(s,{...v,cards:[blind,reserve,{...lower,face:4}]},choice),-2);
    assert.equal(preferVisibleMatch(s,{...v,cards:[blind,reserve,{...plain,forecast:true}]},choice),-2);
    for(const extra of [{legacyBatch:true},{replayingPick:true},{mappedOrdinary:false}])
        assert.equal(preferVisibleMatch({...s,...extra},v,choice),1);
    assert.equal(preferVisibleMatch(s,v,{action:1,checked:true,risk:'probe'}),1);
    // All three possible copies are already on screen.
    s.supply={quotas:[[3,0],[3,0],[3,0]]};
    assert.equal(preferVisibleMatch(s,v,choice),1);
    s.supply={quotas:[[6,0],[3,0]]};
    assert.equal(preferVisibleMatch(s,v,choice),3);
    slots[1][0]=10;
    assert.equal(preferVisibleMatch(s,v,choice),1);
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
    const color={...s,mappedOrdinary:false,mappedColor:true,world:{colors:{remaining:2}}};
    assert.equal(preferVisibleMatch(color,view,forced),-4);
    color.world.colors.remaining=1;
    assert.equal(preferVisibleMatch(color,view,forced),1);
    assert.equal(preferVisibleMatch(color,view,{...forced,routes:new Map([[-4,0],[1,1]])}),-4);
    assert.equal(preferVisibleMatch({...color,mappedColor:false},view,forced),-4);
    const paid={...s,mappedOrdinary:false,activeGold:true,remaining:{template:true}};
    const board={...leaf,blind:false};
    const after={...view,cards:[top,board,under]};
    assert.equal(preferVisibleMatch(paid,after,forced),1);
    assert.equal(preferVisibleMatch(paid,after,{action:-4}),1);
    assert.equal(preferVisibleMatch({...paid,remaining:null},after,forced),-4);
    assert.equal(preferVisibleMatch({...paid,remaining:{template:false}},after,forced),-4);
    assert.equal(preferVisibleMatch(paid,{...after,lastUndo:1},forced),-4);
    assert.equal(preferVisibleMatch(paid,after,{...forced,routes:new Map([[-4,0],[1,1]])}),-4);
    for(const c of [{...board,forecast:true},{...board,ready:false},{...board,face:14}])
        assert.equal(preferVisibleMatch(paid,{...after,cards:[top,c,under]},forced),-4);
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
{
    const s={...session('regular'),mappedOrdinary:false,activeGold:true,complete:true};
    const gold=supplyGoldForShape(shape,{planGold:{limit:2}},[],null,{memory:{},record(){}});
    s.goldPolicy=gold;
    const ticking={cards:[{id:1,ready:true,gold:1},{id:2,ready:true,gold:1},{id:3,ready:false,gold:1}]};
    const losses=[];
    globalThis.templatePick=(_,buffer)=>{
        losses.push(new Int32Array(buffer)[61]);
        return -1;
    };
    try{
        review(s,v,1);
        gold.record(ticking,'move_out');
        assert.equal(gold.expired,0);
        gold.record(ticking,1);
        assert.equal(gold.expired,1);
        review(s,v,1);
        review(s,v,1);
        assert.deepEqual(losses,[0,1]);
    }finally{delete globalThis.templatePick;}
}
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

// A tray comparison must not evict the layout's prior review. The
// native code verifies the full route and remaining item permissions.
{
    const s=session('regular'),seen=[],modes=[];
    const report={scores:[10,2],prefix:[1,2]};
    globalThis.templatePick=(_,buffer)=>{
        const state=new Int32Array(buffer);
        seen.push([state[59],state[6],state[60]]);
        modes.push(state[62]);
        return state[59]===5 ? 1 : -1;
    };
    try{
        for(let i=0;i<2;i++){
            assert.equal(review(s,v,1),1);
            assert.equal(reviewTray(s,v,1,report),2);
            assert.deepEqual(report,{});
        }
        assert.equal(reviewTray(s,{...v,cards:[...cards].reverse()},1),2);
        for(const a of [null,'revive','shuffle'])assert.equal(reviewTray(s,v,a),a);
        for(const flags of [{replayingPick:true},{legacyBatch:true},{mappedOrdinary:false}])
            assert.equal(reviewTray({...s,...flags},v,1),1);
        for(const fields of [{active:18},{active:249},{tray:[1,2,3]},{items:{},active:30}])
            assert.equal(reviewTray(s,{...v,...fields},1),1);
        assert.deepEqual(seen,[[0,0,0],[5,0,0]]);
        assert.deepEqual(modes,[0,0]);
        assert.equal(reviewTray(s,{...v,active:246},1),2);
        assert.equal(reviewTray(s,{...v,active:168},'move_out'),'move_out');
        // Two known copies can lead to a different confirmed clear
        // even when the player no longer has items.
        assert.equal(reviewTray(s,{...v,tray:[1,2,2,4],items:{}},1),2);
        assert.equal(reviewTray(s,{...v,tray:[1,2,2,4]},'move_out'),'move_out');
        assert.equal(reviewTray(s,{...v,items:{}},1),2);
        assert.equal(reviewTray(s,{...v,lastUndo:2},1),1);
        assert.equal(reviewTray(s,{...used,tray:[1,2,3,4,5,6]},1),1);
        assert.equal(reviewTray(s,v,'move_out'),2);
        assert.deepEqual(seen.slice(-3),[[5,0,0],[5,0,0],[5,-102,0]]);
        const plain={...s,mappedOrdinary:false};
        const colorful={...plain,mappedColor:true,world:{colors:{
            shown:0,known:[0,1,2],fixed:new Set([0]),taken:new Uint8Array(18)
        }}};
        const paid={...plain,cleared:0,remaining:{template:true,layout:slots,total:v.active}};
        assert.ok(modes.every(p=>p===0));
        assert.equal(reviewTray(colorful,{...v,active:204},1),2);
        assert.equal(reviewTray(colorful,{...v,active:207},1),1);
        assert.equal(reviewTray(paid,v,1),2);
        assert.equal(reviewTray({...plain,activeGold:true,complete:true},v,1),1);
        assert.deepEqual(modes.slice(-2),[0,0]);
    }finally{delete globalThis.templatePick;}
}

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
