import {decide} from './screen_strategy.mjs';
// The rollout copies evidence including sets, maps, and typed arrays during lookahead.
globalThis.structuredClone=function clone(x,seen=new Map()) {
    if(x===null||typeof x!=='object')return x;
    if(seen.has(x))return seen.get(x);
    if(ArrayBuffer.isView(x))return x.slice();
    const out=Array.isArray(x)?[]:x instanceof Set?new Set():x instanceof Map?new Map():{};
    seen.set(x,out);
    if(x instanceof Set)for(const v of x)out.add(clone(v,seen));
    else if(x instanceof Map)for(const [k,v] of x)out.set(clone(k,seen),clone(v,seen));
    else for(const k of Object.keys(x))out[k]=clone(x[k],seen);
    return out;
};
globalThis.advise=message=>JSON.stringify(decide(JSON.parse(message)));

