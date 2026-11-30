const {test} = require('node:test');
const assert = require('node:assert/strict');
let Scene;
try { ({Scene} = require('../web/roomy-scene.js')); } catch {}
const fixture = () => ({id:'root',name:'Disk',children:[
 {id:'a',path:'/a',name:'A',size:70,children:[
  {id:'x',path:'/a/x',name:'X',size:40,children:[{id:'f',path:'/a/x/f',size:40}]},
  {id:'y',path:'/a/y',name:'Y',size:30}]},
 {id:'b',path:'/b',name:'B',size:30}]});
function create(){assert.equal(typeof Scene,'function','scene controller is available');return new Scene(fixture());}
const rect = (s,k,t) => s.frame(t).find(e=>e.key===k)?.rect;
const close = (a,b) => {for(const k of ['x','y','width','height'])assert.ok(Math.abs(a[k]-b[k])<1e-8,`${k}: ${a[k]} != ${b[k]}`);};
test('children expand from their visible preview and returning restores saved camera',()=>{
 const s=create();s.setCamera({x:.12,y:.1,z:1.7},0);const before=rect(s,'/a/x',0);
 s.navigate('/a',0);close(rect(s,'/a/x',0),before);s.frame(1000);
 assert.equal(s.currentKey,'/a');assert.ok(rect(s,'/a/x',1000).width>before.width/1.7);
 s.back(1100);s.frame(2200);assert.equal(s.currentKey,'root');assert.deepEqual(s.camera,{x:.12,y:.1,z:1.7});
 close(rect(s,'/a/x',2200),before);
});
test('interrupting enter with back or another enter starts at the rendered geometry',()=>{
 const s=create();s.navigate('/a',0);const midway=rect(s,'/a/x',110);
 s.back(110);close(rect(s,'/a/x',110),midway);s.navigate('/a',150);
 const interrupted=rect(s,'/a/x',180);s.navigate('/a/x',180);close(rect(s,'/a/x',180),interrupted);
 s.frame(1200);assert.equal(s.currentKey,'/a/x');assert.equal(s.isAnimating,false);
});
test('camera input interrupts navigation without a delayed completion resetting it',()=>{
 const s=create();s.navigate('/a',0);s.frame(90);s.setCamera({x:.1,y:.08,z:2},90);
 s.frame(1000);assert.equal(s.currentKey,'/a');assert.deepEqual(s.camera,{x:.1,y:.08,z:2});
});
test('tree replacement keeps path identity despite changed IDs and falls back to surviving ancestor',()=>{
 const s=create();s.navigate('/a',0);s.navigate('/a/x',1000);s.frame(2000);
 const updated=fixture();updated.children[0].id='new-a';updated.children[0].children[0].id='new-x';s.replaceTree(updated,2100);
 assert.equal(s.currentKey,'/a/x');assert.equal(s.current.id,'new-x');
 updated.children[0].children.shift();s.replaceTree(updated,2200);assert.equal(s.currentKey,'/a');
 s.back(2300);assert.equal(s.currentKey,'root');
});
test('only the latest tree update is applied after a gesture and removed drag target is rejected',()=>{
 const s=create();s.beginGesture('/a');const first=fixture();first.children[0].name='old';s.replaceTree(first,10);
 const latest=fixture();latest.children.shift();s.replaceTree(latest,20);
 assert.equal(s.node('/a').name,'A');s.endGesture(30);assert.equal(s.node('/a'),null);assert.equal(s.gesture,null);
});
test('reduced motion settles synchronously and empty trees remain usable',()=>{
 const s=create();s.reducedMotion=true;s.navigate('/a',0);assert.equal(s.isAnimating,false);
 s.replaceTree({id:'root',children:[]},1);assert.equal(s.currentKey,'root');assert.equal(s.frame(2).length,0);
 assert.equal(s.back(2),false);
});
test('a filtered view and its camera are restored by back, and live updates keep colors stable',()=>{
 const s=create();s.setQuery('A',0);s.setCamera({x:.1,y:.1,z:2},0);const c=s.frame(0).find(e=>e.key==='/a').color;
 s.navigate('/a',0);assert.equal(s.query,'');s.back(1000);assert.equal(s.query,'A');assert.equal(s.camera.z,2);
 const data=fixture();data.children.reverse();s.replaceTree(data,2000);s.frame(3000);
 assert.equal(s.frame(3000).find(e=>e.key==='/a').color,c);
});
test('hit testing follows current animated rectangles, excludes previews and hidden exiting nodes',()=>{
 const s=create();s.navigate('/a',0);const f=s.frame(100);const e=f.find(e=>e.key==='/a/x');
 assert.equal(s.hit(e.rect.x+e.rect.width/2,e.rect.y+e.rect.height/2,100)?.key,'/a/x');
 assert.ok(s.interactive(100).every(e=>e.parentKey==='/a'));
});

test('navigation freezes during pointer capture and resumes from the same frame',()=>{
 const s=create();s.navigate('/a',0);const before=rect(s,'/a/x',100);
 s.beginGesture('/a/x',100);close(rect(s,'/a/x',350),before);
 s.endGesture(400);close(rect(s,'/a/x',400),before);s.frame(1000);assert.equal(s.isAnimating,false);
});
test('resizing mid-transition preserves the frame and settles to the new bounds',()=>{
 const s=create();s.navigate('/a',0);const before=rect(s,'/a/x',90);s.setSize(640,420,90);
 close(rect(s,'/a/x',90),before);s.frame(900);for(const e of s.interactive(900))assert.ok(e.rect.x>=0&&e.rect.x+e.rect.width<=1);
});
test('growth does not reorder sibling partitions and forward restores its own view',()=>{
 const s=create();const a=rect(s,'/a',0),b=rect(s,'/b',0);const data=fixture();data.children[1].size=900;s.replaceTree(data,1);s.frame(1000);
 assert.equal(Math.sign(rect(s,'/a',1000).x-rect(s,'/b',1000).x),Math.sign(a.x-b.x));
 s.navigate('/a',1000);s.setCamera({x:.1,y:.2,z:2},1600);s.back(2000);s.forward(2600);assert.equal(s.currentKey,'/a');assert.equal(s.camera.z,2);
});
test('when the current directory disappears, fallback clears its filter and camera',()=>{
 const s=create();s.navigate('/a',0);s.setQuery('X',500);s.setCamera({x:.2,y:.2,z:3},1000);
 const data=fixture();data.children.shift();s.replaceTree(data,1500);assert.equal(s.currentKey,'root');assert.equal(s.camera.z,1);assert.equal(s.query,'');
});
test('search can find a nested file without duplicate ancestor previews',()=>{
 const s=create();s.setQuery('/a/x/f',0);s.frame(1000);
 assert.deepEqual(s.interactive(1000).map(e=>e.key),['/a/x/f']);
});
test('unchanged scan snapshots do not restart an in-flight navigation',()=>{
 const s=create();s.navigate('/a',0);for(const t of [100,200,300,400])s.replaceTree(fixture(),t);
 s.frame(450);assert.equal(s.isAnimating,false);assert.equal(s.currentKey,'/a');
});
test('a resize during pointer capture is deferred and resumes without a delayed start',()=>{
 const s=create();s.navigate('/a',0);const before=rect(s,'/a/x',100);s.beginGesture('/a/x',100);s.setSize(640,420,200);
 close(rect(s,'/a/x',300),before);s.endGesture(400);s.frame(850);assert.equal(s.width,640);assert.equal(s.isAnimating,false);
});
