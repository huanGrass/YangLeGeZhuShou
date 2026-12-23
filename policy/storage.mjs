// Only map files and the verified round checkpoint are visible to the policy.
// Stage data in memory. The application writes and replaces the target atomically.
const staged = new Map();
let sequence=0;
export const randomUUID=()=>String(++sequence);
export const createHash=()=>({update:value=>({digest:()=>host('sha256',value)})});
export const join=(_,name)=>name;
export const mkdirSync=()=>{};
export const readdirSync=()=>host('list','').map(name=>({name,isFile:()=>true}));
export const readFileSync=name=>host('read',name);
export const statSync=name=>({size:host('size',name)});
export const existsSync=name=>host('exists',name);
export const unlinkSync=name=>staged.delete(name);
export function writeFileSync(name,data) {
    if(staged.has(name))throw Error('duplicate staged file');
    staged.set(name,data);
}
export function renameSync(name,target) {
    if(!staged.has(name))throw Error('missing staged file');
    const data=staged.get(name);
    staged.delete(name);
    host('save',target+'\n'+data);
}

