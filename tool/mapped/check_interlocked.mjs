// Synthetic blocking graphs exercise the trigger without shipping any daily deal.
import assert from 'node:assert/strict';
import {prepareShape} from '../../policy/gold_open_play.mjs';
import {interlockedPiles,layoutKey,ordinaryPlan,plansFor,review,reviewTray} from '../../policy/template_review.mjs';
import {describe} from './calibrate.mjs';

function layout(groups,{blind=false,joined=false,levels=22,width=3}={}){
    const sequence=[],blockers=[];
    for(let level=0;level<levels;level++){
        for(let group=0;group<groups;group++)for(let offset=0;offset<width;offset++){
            const previous=sequence.length-groups*width;
            const above=level?[previous]:[];
            if(level && offset+1<width)above.push(previous+1);
            if(joined && level && group && offset===0)above.push(previous-1);
            sequence.push([offset+group*width,level,blind && group===0?2:1]);
            blockers.push(above);
        }
    }
    return prepareShape({sequence,blockers});
}

const deep=layout(2,{levels:32});
assert.equal(interlockedPiles(deep),true);
assert.equal(interlockedPiles(deep),true);
for(const shape of [
    layout(1),layout(3),layout(4),layout(2,{levels:14}),layout(2,{blind:true}),
    layout(2,{joined:true}),layout(2,{width:1}),
])assert.equal(interlockedPiles(shape),false);

const view={
    active:192,tray:[1,2,3,4,5],items:{move_out:true,revive:true,undo:true,shuffle:true},
    cards:[{id:11,face:2,ready:true},{id:12,face:1,ready:true},{id:13,face:3,ready:false}],
};
const snapshot=structuredClone(view);
function synthetic(shape,scale){
    const slots=shape.sequence.map(([x,y],i)=>[21+x*scale,37+y*scale/2,false,shape.blockers[i]]);
    const live=new Uint8Array(slots.length).fill(1);
    const memory={shape,live,slots:new Map([[11,0],[12,1],[13,2]])};
    return {mappedOrdinary:true,base:{memory},round:{slots},pitch:80,
        faces:new Map(),columns:new Map(),totals:new Uint8Array(18)};
}

// Three towers of widths 4, 3 and 3. Joining the last two four layers
// down makes a broad shared cover without joining their lower cores.
function towers({join=4,widths=[4,3,3],levels=24,extra=0,neck=false}={}){
    const sequence=[],blockers=[],stride=widths.reduce((a,b)=>a+b);
    for(let i=0;i<extra;i++){
        sequence.push([stride+i,0,1]);
        blockers.push([]);
    }
    for(let layer=0;layer<levels;layer++)for(const [group,width] of widths.entries()){
        for(let x=0;x<width;x++){
            const previous=sequence.length-stride;
            const above=layer?[previous]:[];
            if(layer && x+1<width)above.push(previous+1);
            if(layer===join && group===2 && x===0)above.push(previous-1);
            if(!group && layer===1 && x<2)for(let i=0;i<extra;i++)above.push(i);
            if(!group && neck && layer===levels-5){
                above.length=0;
                if(!x)for(let i=0;i<width;i++)above.push(previous+i);
            }
            sequence.push([(sequence.length-extra)%stride,layer,1]);
            blockers.push(above);
        }
    }
    return prepareShape({sequence,blockers});
}

// Pair non-adjacent template indices. The first two towers by themselves
// have no shared blockers. All four have the same number of interior slots.
function coveredPairs(change=''){
    const sequence=[],blockers=[];
    function add(x,y,above){
        sequence.push([x,y,1]);
        blockers.push(above);
    }
    for(let i=0;i<8;i++)add(i,0,[]);
    for(let layer=1;layer<=16;layer++)for(let g=0;g<4;g++)for(let j=0;j<4;j++){
        const prev=sequence.length-16;
        let above=j===3?[prev]:[prev,prev+1];
        if(layer===1){
            const bridge=4+2*(g%2);
            above=j<2?[g]:[bridge,bridge+1];
            if(change==='narrow' && !g && j===1)above.push(bridge);
            if(change==='cross' && !g && j===2)above.push(6);
            if(change==='separate' && g===2)above=[g];
        }
        if(change==='unequal' && layer===3 && !g && !j)above=[];
        add(4*g+j,layer,above);
    }
    return prepareShape({sequence,blockers});
}
function checkPairs(){
    const shape=coveredPairs(),session=synthetic(shape,80);
    assert.equal(ordinaryPlan(session),'branches');
    for(const which of ['narrow','separate','cross','unequal']){
        const other=synthetic(coveredPairs(which),80);
        other.reviewV1={plan:'branches',layout:layoutKey(other.round.slots,80)};
        assert.equal(ordinaryPlan(other),'regular');
    }
    const fallback=synthetic(shape,80);
    fallback.reviewV1={plan:'regular',layout:layoutKey(fallback.round.slots,80)};
    assert.equal(ordinaryPlan(fallback),'regular');
    const cases=[
        [session,view,true],
        [session,{...view,active:165},false],
        [session,{...view,items:{...view.items,revive:false}},true],
        [session,{...view,items:{...view.items,revive:false,move_out:false}},false],
        [session,{...view,items:{...view.items,revive:false},tray:[1,1,2,3,4,5]},false],
        [fallback,view,false],
    ];
    let calls=0;
    globalThis.templatePick=(_layout,buffer,output)=>{
        const words=new Int32Array(buffer);
        const opening=cases[calls++][2];
        assert.equal(words[59],opening?4:0);
        for(let i=0;i<4;i++){
            const role=i%2?1<<16:1<<17;
            assert.equal(words[64+40+4*i],256+(opening?role:0));
        }
        new Float32Array(output).set([0,1]);
        return 1;
    };
    for(const [current,state] of cases)assert.equal(review(current,state,11),12);
    assert.equal(calls,cases.length);
}

function checkBranches(){
    const shape=towers(),session=synthetic(shape,80);
    assert.equal(ordinaryPlan(session),'branches');
    assert.equal(interlockedPiles(shape),false);
    const archive=shape.sequence.map(([x,y,k])=>[x,y,24-y,k]);
    const choice=describe(archive,()=>({slots:structuredClone(session.round.slots)}));
    assert.equal(choice.baseline,'branches');
    assert.deepEqual(choice.plans,plansFor(shape));
    // The same extra cover touches two cards. Count each blocker once.
    // At 40 the effort is equal even though one core remains larger.
    assert.equal(ordinaryPlan(synthetic(towers({extra:39}),80)),'branches');
    for(const other of [
        towers({extra:40}),towers({extra:41}),towers({neck:true}),
        towers({join:2}),towers({join:-1}),towers({join:-1,widths:[7,3,1]}),
        towers({levels:16}),layout(3),deep,
    ]){
        const off=synthetic(other,80);
        off.reviewV1={plan:'branches',layout:layoutKey(off.round.slots,80)};
        assert.notEqual(ordinaryPlan(off),'branches');
    }
    for(const [plan,layout,expected] of [
        ['regular',choice.layout,'regular'],['twin',choice.layout,'branches'],
        ['regular','stale','branches'],
    ]){
        const override=synthetic(shape,80);
        override.reviewV1={plan,layout};
        assert.equal(ordinaryPlan(override),expected);
    }
    let calls=0;
    globalThis.templatePick=(_layout,buffer,output)=>{
        const words=new Int32Array(buffer);
        const opening=words[1]>165 && ((words[4]&1) || ((words[4]&2) && words[5]<6));
        assert.equal(words[59],opening?3:0);
        assert.equal(words[64+3],256);
        // Positions 30 and 34 are covered. No face or ready bit is passed.
        assert.equal(words[64+30],256+(opening?1<<17:0));
        assert.equal(words[64+34],256+(opening?1<<16:0));
        new Float32Array(output).set([0,10]);
        calls++;
        return 1;
    };
    const report={};
    assert.equal(review(session,view,11,false,report),12);
    assert.equal(report.relative,false);
    assert.deepEqual(report.scores,[0,10,null]);
    assert.equal(review(session,{...view,cards:[...view.cards].reverse()},11),12);
    assert.equal(review(session,view,'shuffle'),'shuffle');
    assert.equal(calls,1);
    for(const active of [168,165,90])assert.equal(review(session,{...view,active},11),12);
    assert.equal(review(session,{...view,items:{...view.items,revive:false}},11),12);
    assert.equal(calls,5);
    // The route belongs to the new first pick. Stop at a covered slot
    // and remap the visible part if a cached frame changes input order.
    const grouped=synthetic(shape,80);
    let searches=0;
    globalThis.templatePick=(_layout,_state,_output,route)=>{
        searches++;
        new Int32Array(route).set([1,0,2,0]);
        return 1;
    };
    const order={},reverse={};
    assert.equal(review(grouped,view,11,false,order),12);
    assert.deepEqual(order.prefix,[1,0]);
    assert.equal(review(grouped,{...view,cards:[...view.cards].reverse()},11,false,reverse),12);
    assert.deepEqual(reverse.prefix,[1,2]);
    assert.equal(searches,1);
    const undone={};
    assert.equal(review(grouped,{...view,lastUndo:11},11,false,undone),12);
    assert.deepEqual(undone.prefix,[1]);
    assert.equal(searches,2);
    // Taller templates can use this opening from the first pick. Regular
    // and paired reviews keep their existing upper limit of 285.
    const tall=synthetic(towers({levels:30}),82);
    const first={...view,active:300,tray:[]};
    globalThis.templatePick=(layout,buffer)=>{
        assert.equal(new Int32Array(buffer)[59],3);
        assert.equal(new Int32Array(layout)[5],8);
        calls++;
        return 1;
    };
    assert.equal(review(tall,first,11),12);
    assert.equal(review(tall,{...first,items:{...first.items,revive:false}},11),12);
    assert.equal(review(tall,{...first,items:{...first.items,revive:false,move_out:false}},11),11);
    assert.equal(review(tall,{...first,items:{move_out:true},tray:[1,1,2,3,4,5]},11),11);
    assert.equal(review(synthetic(towers({join:-1,levels:30}),82),first,11),11);
    assert.equal(review(synthetic(layout(2,{levels:50}),80),first,11),11);
    assert.equal(calls,7);
    // A removed position retains only its role in the fixed template.
    // An older two-argument host, a stale result or an unavailable item
    // must not turn an opening into a blocked pick or a spent tool.
    session.base.memory.live[30]=0;
    globalThis.templatePick=(_layout,buffer)=>{
        const words=new Int32Array(buffer);
        assert.equal(words[64+30],1<<17);
        assert.equal(words[59],3);
        return words[6]===0?30:-104;
    };
    assert.equal(review(session,view,11),11);
    assert.equal(review(session,view,12),12);
    const other=synthetic(shape,80);
    other.mappedOrdinary=false;
    assert.equal(review(other,view,11),11);
    globalThis.templatePick=(_layout,buffer)=>{
        const words=new Int32Array(buffer);
        assert.equal(words[59],0);
        assert.equal(words[64+30],256);
        return 1;
    };
    const colors={taken:[],known:new Set(),shown:0};
    assert.equal(review({...other,mappedColor:true,world:{colors}},view,11),12);
    assert.equal(review({...other,activeGold:true,complete:true},view,11),12);
    assert.deepEqual(view,snapshot);
}
try {
    checkBranches();
    checkPairs();
    // Only a crowded tray gets a layout-specific comparison. Reusing
    // the geometry after a plan override must not reuse the prior mode.
    for(const [shape,plan,mode] of [
        [deep,'twin',2],[deep,'opening',1],[deep,'regular',0],
        [layout(3,{levels:27}),'regular',0],[layout(3,{levels:28}),'regular',1],
        [towers(),'branches',0],[coveredPairs(),'branches',0],
    ]){
        const s=synthetic(shape,80),requests=[];
        s.reviewV1={layout:layoutKey(s.round.slots,80),plan};
        assert.equal(ordinaryPlan(s),plan);
        globalThis.templatePick=(_,state)=>{
            const words=new Int32Array(state);
            requests.push([words[59],words[62]]);
            return -1;
        };
        assert.equal(reviewTray(s,view,11),11);
        assert.equal(reviewTray(s,{...view,active:150},11),11);
        assert.equal(reviewTray(s,view,11),11);
        assert.deepEqual(requests,[[5,mode],[5,mode],[5,mode]]);
    }
    for(const plan of ['twin','opening','regular','late','pressure','pressureFast','rescue','branches','invalid']){
        const session=synthetic(deep,82);
        session.reviewV1={layout:layoutKey(session.round.slots,80),plan};
        assert.equal(ordinaryPlan(session),['opening','regular'].includes(plan)?plan:'twin');
    }
    for(const scale of [77,79.5,80,82,83]){
        const session=synthetic(deep,scale);
        let calls=0;
        globalThis.templatePick=(layout,state)=>{
            const data=new Int32Array(state),coordinates=new Int32Array(layout);
            assert.equal(data[59],1);
            assert.equal(coordinates[5],8);
            assert.equal(coordinates.at(-4),124); // full height at half-tile spacing
            assert.equal(data[64+3],256); // present but never observed
            calls++;
            return calls===1?1:calls===2?2:-104;
        };
        assert.equal(review(session,view,11),12);
        assert.equal(review(session,view,11),12);
        assert.equal(calls,1);
        assert.equal(review(session,view,12),12); // covered suggestion
        assert.equal(review(session,view,11),11); // opening cannot spend a shuffle
        assert.equal(review(session,view,'shuffle'),'shuffle');
        assert.equal(review(session,view,'revive'),'revive');
        assert.equal(review(session,view,13),13);
        assert.equal(calls,3);
        const spent={...view,items:{...view.items,revive:false}};
        assert.equal(review(session,spent,11),'shuffle');
        assert.equal(calls,4);
        assert.deepEqual(view,snapshot);
    }
    // A special layout may compare a valid item before a revive. Never
    // return an unavailable item or undo a move the session cannot locate.
    {
        const active=synthetic(deep,80);
        const tight={...view,active:120};
        let code=-104,visits=0;
        globalThis.templatePick=(layout,state)=>{
            visits++;
            assert.equal(new Int32Array(state)[59],1);
            return code;
        };
        assert.equal(review(active,tight,11),'shuffle');
        code=-102;
        assert.equal(review(active,tight,'shuffle'),'move_out');
        assert.equal(review(active,{...tight,items:{...tight.items,move_out:false}},12),12);
        code=-103;
        assert.equal(review(active,tight,12),12);
        code=-104;
        assert.equal(review(active,{...tight,active:165},12),'shuffle');
        assert.equal(review(active,{...tight,active:168},12),12);
        assert.equal(review(active,{...tight,active:18},12),12);
        assert.equal(review(active,{...tight,tray:[1,2,3]},12),12);
        assert.equal(visits,8);
        assert.deepEqual(view,snapshot);
    }

    const ordinary=synthetic(layout(3),83);
    let calls=0;
    globalThis.templatePick=(layout,state)=>{
        calls++;
        assert.equal(new Int32Array(state)[59],0);
        // Leave the original projection alone for other shapes.
        assert.equal(new Int32Array(layout).at(-4),Math.round(21*4*83/80));
        return -1;
    };
    assert.equal(review(ordinary,view,11),11);
    assert.equal(review({...ordinary,mappedOrdinary:false},view,11),11);
    assert.equal(calls,1);

    // A pitch outside the template tolerance or a single off-grid slot
    // must not rescale the rest of the board.
    for(const scale of [82,85]){
        const session=synthetic(deep,scale);
        if(scale===82)session.round.slots[1][0]+=.3;
        globalThis.templatePick=(layout,state)=>{
            calls++;
            assert.equal(new Int32Array(state)[59],1);
            assert.equal(new Int32Array(layout).at(-4),Math.round(31*4*scale/80));
            return -1;
        };
        assert.equal(review(session,view,11),11);
    }
    assert.equal(calls,3);
    const color=synthetic(deep,82);
    color.mappedOrdinary=false;
    color.mappedColor=true;
    color.world={colors:{taken:[],known:new Set(),shown:0}};
    globalThis.templatePick=(layout,state)=>{
        const words=new Int32Array(state);
        assert.equal(words[0],1);
        assert.equal(words[59],0);
        calls++;
        return -1;
    };
    assert.equal(review(color,view,11),11);
    assert.equal(calls,4);
} finally {
    delete globalThis.templatePick;
}
console.log('Interlocked and branching piles, projection and public-view checks passed.');
