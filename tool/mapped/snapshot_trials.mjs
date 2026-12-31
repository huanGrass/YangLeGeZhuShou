// Replay public frames through the application's normal confirmation path.
// Each deal has its own in-memory host. Only the simulator retains slot IDs.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';

function storage(modules,cloud,files){
    return (op,value)=>{
        switch(op){
            case 'module':return modules(op,value);
            case 'cloud':return cloud;
            case 'list':return [...files.keys()];
            case 'exists':return files.has(value);
            case 'read':return files.get(value);
            case 'size':return Buffer.byteLength(files.get(value));
            case 'length':return Buffer.byteLength(value);
            case 'sha256':return createHash('sha256').update(value).digest('hex');
            case 'save':{
                const split=value.indexOf('\n');
                assert(split>0);
                files.set(value.slice(0,split),value.slice(split+1));
                return true;
            }
            default:throw Error('Unexpected host operation '+op);
        }
    };
}

export function snapshots(decide,sim,template,{kind,snapshot,measure,previous,at,rules,colors=[],auto}){
    const matched=snapshot==='single'||snapshot==='multi',multiStep=snapshot==='multi';
    const layout=template.map(([x,y,blind,ps])=>[x/10,y/10,blind,ps]);
    const empty={mode:'ordinary',layout:[],colors:[]};
    const cloud=matched?{date:'2000-01-01',daily:empty,world:empty,[kind]:{mode:rules,colors,layout}}:null;
    const seenFaces=new Set();
    const modules=globalThis.host;
    const files=new Map(),result={tape:[],prompts:0,groups:0};
    if(previous){
        const data=previous.history;
        assert(!matched && data.nodes?.length && data.rounds===1 && !data.layout && !data.cloud);
        const record=JSON.stringify(data);
        // Use the same filename as ManualHistory and the Dart storage host.
        const anchor=createHash('sha256').update(JSON.stringify(data.anchor)).digest('hex');
        files.set('manual-v1-'+data.anchor.points.length+'-'+anchor+'.json',record);
        result.historyHash=createHash('sha256').update(record).digest('hex');
        Object.assign(result,{previous:previous.id,learnedAt:previous.learnedAt,known:data.nodes.length});
    }
    globalThis.host=storage(modules,cloud,files);
    if(measure)result.times=[];
    let spent=[],previousCount=0;
    try{
        while(sim.left){
            assert(result.tape.length<template.length+20);
            const raw=sim.observe();
            const input=structuredClone(raw);
            for(const card of input.cards){
                delete card.slot;
                if(matched && card.marked)seenFaces.add(card.face);
            }
            input.items=Object.fromEntries(Object.entries(input.items).map(([key,v])=>[key,!!v]));
            Object.assign(input,{rules:auto?'auto':rules,multiStep,colorFaces:[...seenFaces].sort((a,b)=>a-b),
                spent,undoFace:sim.undoFace});
            const start=measure?performance.now():0;
            const hint=decide(input);
            if(measure)result.times.push(Math.round((performance.now()-start)*1000));
            if(hint.expectedSteps){
                assert.equal(hint.expectedSteps,previousCount,'Incorrect predicted prefix');
                result.expectedMatches=(result.expectedMatches??0)+1;
                if(previousCount>1)result.expectedGroups=(result.expectedGroups??0)+1;
            }
            if(hint.outOfSync || hint.awaitingMove){
                // A unique pick must be confirmed. Score an unresolved
                // frame as a loss, without substituting the simulated move.
                assert(result.tape.length>0);
                result.unconfirmed=true;
                break;
            }
            assert(!hint.issue && hint.learning && !!hint.complete===matched);
            assert.equal(hint.cloudMap?.kind,matched?kind:undefined);
            if(matched && rules==='color'){
                assert.equal(hint.profile,'color');
                assert.equal(hint.colorKnown,colors.length);
            }
            assert.equal(hint.cleared,template.length-sim.left);
            if(auto){
                assert(hint.profile===rules || hint.profile==='ordinary');
                if(hint.profile===rules)result.recognizedAt??=result.prompts;
            }
            if(previous && !result.prompts)assert.equal(hint.prior,1);
            // Record a partial learning file before victory. Never carry a
            // live checkpoint, the hidden deal or the current tray forward.
            if(at!==undefined && (!at || result.prompts<=at)){
                const key=[...files.keys()].find(k=>k.startsWith('manual-v1-'));
                if(key){
                    result.learnedAt=result.prompts;
                    result.history=files.get(key);
                }
            }
            result.prompts++;
            if(hint.item!=null){
                const move=hint.item;
                assert(hint.index==null && !hint.multiPick && raw.items[move] && !result[move]);
                result[move]=sim.left;
                result.tape.push(move);
                sim.step(move,raw);
                spent=[move];
                previousCount=1;
                continue;
            }
            if(hint.index==null){
                assert(!hint.multiPick);
                result.tape.push(null);
                break;
            }
            const picks=hint.multiPick??[hint.index];
            assert(picks[0]===hint.index && new Set(picks).size===picks.length);
            if(hint.multiPick){
                assert(multiStep && !hint.risk && picks.length>=2 && picks.length<=6);
                result.groups++;
            }
            spent=[];
            previousCount=picks.length;
            for(const i of picks){
                const c=raw.cards[i];
                assert(c?.face && !c.parents.length);
                if(picks.length>1)assert(!c.blind && !c.reserve);
                // Special replays use the visible index. The reward can
                // remove buried positions that have no new slot mapping.
                result.tape.push(rules==='ordinary'?c.slot??(-1-c.x/80):i);
                const before=sim.left,reward=sim.step(i,raw);
                if(rules==='gold' && reward){
                    result.paid=before;
                    result.bonus=reward;
                    result.payAt=result.tape.length;
                }
                if(picks.length>1)assert(sim.observe().tray.length<7);
            }
        }
        if(at!==undefined){
            assert(result.history,'Missing first-deal record');
            result.history=JSON.parse(result.history);
        }
        result.left=sim.left;
        return result;
    }finally{
        // Release the UI session after recording the simulator outcome.
        decide({victory:true});
        globalThis.host=modules;
    }
}
