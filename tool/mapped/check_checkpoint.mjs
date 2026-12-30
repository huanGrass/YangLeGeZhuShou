import assert from 'node:assert/strict';
import {SnapshotCheckpoint} from '../../policy/snapshot_checkpoint.mjs';

// Match the existing storage interface without touching a user's files.
let saved, writes=0, measured=0;
globalThis.host=(action,data)=>{
    if(action==='exists')return false;
    if(action==='length'){
        measured++;
        return Buffer.byteLength(data);
    }
    assert.equal(action,'save');
    assert(data.startsWith('round-v1.json\n'));
    saved=data.slice(data.indexOf('\n')+1);
    writes++;
    return true;
};

const prior={cloud:{mode:'ordinary'},note:'引号", 反斜杠\\, 换行\n🐑',events:[]};
const game={steps:1,history:{original:prior,file:'map'}};
const result={learning:true};
const first={cards:[{face:11}],tray:[],items:{undo:true},note:'[],"events":['};
const copy=structuredClone(first);
const checkpoint=new SnapshotCheckpoint('maps');
checkpoint.windowed=true;
checkpoint.record(game,first,result);
const log={version:1,prior,events:[copy],items:first.items,steps:1,mapFile:'map',mapHash:null};
assert.equal(saved,JSON.stringify(log));
checkpoint.record(game,first,result);
checkpoint.record(game,{...first,tray:[1]},{...result,outOfSync:true});
assert.equal(writes,1);

first.cards[0].face=1;
const earlier=checkpoint.lastVerified;
assert.deepEqual(earlier,copy);
earlier.cards.length=0;
assert.deepEqual(checkpoint.lastVerified,copy);
const middle={...copy,tray:[11]};
game.intermediate=[middle];
game.steps=3;
checkpoint.record(game,first,{...result,usedItem:'undo'});
log.steps=3;
log.items={undo:false};
log.events.push(middle,first);
assert.equal(saved,JSON.stringify(log));
assert.equal(game.intermediate,null);
assert.equal(writes,2);
assert.equal(measured,0);

// Rebuilding the cache from a replayed v1 log must not re-encode its
// contents as strings or lose the last accepted board on a later write.
const resumed=new SnapshotCheckpoint('maps');
resumed.windowed=true;
resumed.begin(game,JSON.parse(saved));
assert.deepEqual(resumed.lastVerified,first);
game.steps++;
const next={...first,tray:[1],items:{undo:false}};
resumed.record(game,next,result);
log.steps++;
log.events.push(next);
assert.equal(saved,JSON.stringify(log));

// A different game discards all previous frames and window metadata.
const fresh={steps:0,history:{file:'new'}};
const other=new SnapshotCheckpoint('maps');
other.record(fresh,first,result);
checkpoint.windowed=false;
checkpoint.record(fresh,first,result);
assert.equal(saved,JSON.stringify({version:1,prior:null,events:[first],
    items:first.items,steps:0,mapHash:null}));

// A frame with many multibyte characters can exceed 12 MiB even if the
// JS string is much shorter. An oversized record must not replace the file.
const previous=saved, warning={...result};
other.record(fresh,{...first,note:'牌'.repeat(4*1024*1024)},warning);
assert.equal(measured,1);
assert(warning.checkpointWarning);
assert.equal(saved,previous);
const limit={...result};
fresh.intermediate=Array(1023).fill(middle);
checkpoint.record(fresh,next,limit);
assert(limit.checkpointWarning);
assert.equal(saved,previous);
assert(!result.checkpointWarning);
console.log('Checkpoint encoding, replay cache, isolation and limits passed.');
