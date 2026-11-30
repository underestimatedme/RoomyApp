const test=require('node:test');
const assert=require('node:assert/strict');
const {cleanupView,spaceForecast}=require('../web/roomy-cleanup.js');
const item=(path,size,risk='green',extra={})=>({id:path,path,name:path.split('/').at(-1),size,risk,undo:true,selectable:true,reclaimEstimate:{kind:'exact',upper:size},...extra});
test('cleanup map contains rule candidates, never ordinary directory capacity or locked data',()=>{
 const v=cleanupView([{key:'cache',name:'缓存',children:[item('/cache/a',10),item('/models/a',20,'amber'),item('/docs',500,'lock')]}]);
 assert.equal(v.bytes,30);assert.equal(v.greenBytes,10);assert.equal(v.reviewBytes,20);
 assert.equal(v.root.children[0].size,30);assert.equal(v.items.length,2);
});
test('overlapping paths and protected ancestors cannot inflate cleanup totals',()=>{
 const v=cleanupView([{key:'cache',name:'缓存',children:[item('/cache/a',30),item('/cache/a/child',20,'amber'),item('/cache/b',80),item('/cache/a',30)]}],['/cache/b/important']);
 assert.equal(v.bytes,30);assert.equal(v.items.length,1);assert.equal(v.items[0].risk,'amber');
});
test('cached candidates remain visible but cannot count as validated releasable space',()=>{
 const v=cleanupView([{key:'cache',name:'缓存',children:[item('/cache/a',30,'green',{cached:true,selectable:false})]}]);
 assert.equal(v.bytes,30);assert.equal(v.eligible.length,0);assert.equal(v.pending,1);
 assert.equal(v.estimate.exact,0);
});
test('missing estimates stay unknown; shared bytes only increase the upper bound',()=>{
 const v=cleanupView([{key:'c',name:'缓存',children:[item('/c/a',10),item('/c/b',40,'green',{reclaimEstimate:{kind:'shared',upper:40}}),item('/c/c',60,'amber',{reclaimEstimate:null})]}]);
 assert.equal(v.estimate.exact,10);assert.equal(v.estimate.possibleAdditional,40);assert.equal(v.unknown,1);
 assert.deepEqual(spaceForecast({free:20,total:100},v),{lower:30,upper:70,unknown:1});
});
test('candidate forecast is capped by volume capacity and unknown volume is not zero free',()=>{
 const v=cleanupView([{key:'c',name:'缓存',children:[item('/c/a',30)]}]);
 assert.equal(spaceForecast({free:90,total:100},v).upper,100);
 assert.equal(spaceForecast({free:0,total:0},v),null);
});
