const {test}=require('node:test');
const assert=require('node:assert/strict');
const {ScanActivity}=require('../web/roomy-scan-activity.js');
function start(){assert.equal(typeof ScanActivity,'function');const s=new ScanActivity();s.start(7,0);return s;}
test('unknown total stays indeterminate as file and directory counts increase',()=>{
 const s=start();s.receive('progress',{generation:7,files:100,directories:10,path:'/a'},500);
 const first=s.view(500);assert.equal(first.busy,true);assert.equal(first.percent,null);assert.match(first.detail,/100/);
 s.receive('progress',{generation:7,files:1000,directories:100},1000);assert.equal(s.view(1000).percent,null);assert.match(s.view(1000).detail,/1,000/);
});
test('cached and partial reports never signal completion',()=>{
 const s=start();s.receive('snapshot',{generation:7,cached:true,complete:false},20);assert.equal(s.view(20).busy,true);assert.match(s.view(20).title,/检查/);
 s.receive('snapshot',{generation:7,complete:false},100);assert.equal(s.view(100).busy,true);
 s.receive('validation',{generation:7,trust:'fresh'},150);assert.equal(s.view(150).busy,true);
});
test('fast validated result finishes immediately without fabricating scan counts',()=>{
 const s=start();s.receive('snapshot',{generation:7,cached:true,complete:false},10);
 s.receive('snapshot',{generation:7,complete:true},120);const v=s.view(9000);
 assert.equal(v.busy,false);assert.match(v.title,/检查完成/);assert.equal(v.elapsed,'0.1 秒');assert.equal(v.percent,null);
});
test('old generations and late progress cannot reopen a terminal scan',()=>{
 const s=start();s.receive('snapshot',{generation:6,complete:true},10);assert.equal(s.view(10).busy,true);
 s.receive('snapshot',{generation:7,complete:true},100);s.receive('progress',{generation:7,files:90},110);assert.equal(s.view(110).busy,false);
 s.start(8,200);s.receive('failed',{generation:7},220);assert.equal(s.view(220).busy,true);
});
test('cancel, failure and a stalled read have distinct honest states',()=>{
 const s=start();assert.match(s.view(11000).detail,/等待/);
 s.receive('cancelled',{generation:7},12000);assert.match(s.view(13000).title,/停止/);assert.equal(s.view(13000).busy,false);
 s.start(8,14000);s.receive('failed',{generation:8,message:'读取失败'},15000);assert.match(s.view(16000).title,/失败/);
});
test('incremental subtree counter resets never imply lost work or a percentage',()=>{
 const s=start();s.receive('progress',{generation:7,files:1000,directories:100},100);
 s.receive('progress',{generation:7,files:20,directories:3},200);
 assert.match(s.view(200).detail,/至少 1,000/);assert.equal(s.view(200).percent,null);
});
test('start rejection can end activity before a generation has been assigned',()=>{
 const s=new ScanActivity();s.start(null,0);s.finish('failed',50,'无法开始扫描');
 assert.equal(s.view(5000).busy,false);assert.equal(s.view(5000).detail,'无法开始扫描');
 assert.equal(s.view(5000).elapsed,'0.1 秒');
});

test('cache followed by actual traversal reports scan completion',()=>{
 const s=start();s.receive('snapshot',{generation:7,cached:true,complete:false},20);
 s.receive('progress',{generation:7,files:50,directories:5},100);s.receive('snapshot',{generation:7,complete:true},200);
 assert.equal(s.view(500).title,'扫描完成');
});
