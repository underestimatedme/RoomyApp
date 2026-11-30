const test=require('node:test');
const assert=require('node:assert/strict');
const ManagementUI=require('../web/management-ui.js');
function view(call,confirm=()=>true) {
  const nodes=new Map(),listeners={};
  const document={getElementById(id){if(!nodes.has(id))nodes.set(id,{value:'',innerHTML:'',textContent:'',hidden:false,disabled:false,dataset:{},style:{},addEventListener(e,f){this[e]=f;}});return nodes.get(id);},
    addEventListener(e,f){listeners[e]=f;},querySelectorAll(){return []}};
  const errors=[],native={call,on(){}};
  return {...ManagementUI.create({document,native,confirm,alert:x=>errors.push(x),notify(){},isBusy:()=>false,onBusy(){},onResult(){}}),nodes,errors};
}
test('late application preview never replaces a newer selected app',async()=>{
  let finishFirst;
  const p=view(async(method,args)=>{
    assert.equal(method,'applicationPreview');
    if(args.id==='a')return new Promise(r=>finishFirst=r);
    return {token:'second',app:{id:'b',title:'B'},parts:[],notices:[]};
  });
  const first=p.previewApp('a'); await p.previewApp('b');
  finishFirst({token:'first',app:{id:'a',title:'A'},parts:[],notices:[]});await first;
  assert.equal(p.state.preview.app.id,'b');
});
test('cancelled uninstall cannot call native and a failed uninstall retains the preview',async()=>{
  const cancelled=view(async()=>assert.fail('must not execute'),()=>false);
  cancelled.state.preview={token:'p',app:{title:'Sample'},parts:[{role:'bundle',entry:{id:'a',selectable:true,size:10}}],notices:[]};
  cancelled.state.checked=new Set(['a']);await cancelled.runUninstall();assert.equal(cancelled.state.busy,false);
  const failed=view(async(method)=>{assert.equal(method,'applicationUninstall');throw Error('应用已启动');});
  failed.state.preview=cancelled.state.preview;failed.state.checked=new Set(['a']);await failed.runUninstall();
  assert.equal(failed.state.preview.token,'p');assert.equal(failed.state.busy,false);assert.match(failed.errors[0],/已启动/);
});
test('uninstall executes only selected native-authorized rows and then invalidates the preview',async()=>{
  let executed;
  const p=view(async(method,args)=>{
    if(method==='applicationUninstall'){executed=args;return {outcomes:[{id:'a',ok:true}],freed:0,trashed:10};}
    if(method==='applicationList')return {apps:[],warnings:[]};assert.fail(method);
  });
  p.state.preview={token:'p',app:{title:'Sample'},parts:[{role:'bundle',entry:{id:'a',size:10,selectable:true}},{role:'data',entry:{id:'b',selectable:false,userProtected:true,size:20}}],notices:[]};
  p.state.checked=new Set(['a','b']);await p.runUninstall();assert.deepEqual(executed,{token:'p',ids:['a']});assert.equal(p.state.preview,null);
});

// ---- Task 11：应用管理改成图标网格，默认不放说明句子 ----
const fs11=require('node:fs'),path11=require('node:path');
const HTML11=fs11.readFileSync(path11.join(__dirname,'../web/index.html'),'utf8');
const appsHtml=()=>HTML11.match(/<section id="appsView"[\s\S]*?<\/section>\s*(?=<section id="growthView")/)[0];
function visibleOnly11(html){let out='',depth=0;for(const part of html.split(/(<details\b[^>]*>|<\/details>)/)){if(/^<details\b/.test(part))depth++;else if(part==='</details>')depth--;else if(depth===0)out+=part;}return out;}
const plain=html=>String(html).replace(/<svg[\s\S]*?<\/svg>/g,' ').replace(/<[^>]*>/g,' ').replace(/&lt;/g,'<').replace(/&gt;/g,'>').replace(/&amp;/g,'&').replace(/\s+/g,' ').trim();
const APPS=[
  {id:'a',title:'Pixel Editor',version:'2.4',bundleID:'com.demo.editor',path:'/Applications/Pixel Editor.app',size:420e6,running:false,system:false},
  {id:'b',title:'Orbit Notes',version:'1.8',bundleID:'com.demo.notes',path:'/Applications/Orbit Notes.app',size:80e6,running:true,system:false,blockReason:'应用正在运行，请先自行退出'}];
function appsView(extra={}){
  const nodes=new Map(),listeners={},calls=[];
  const document={getElementById(id){if(!nodes.has(id))nodes.set(id,{value:'',innerHTML:'',textContent:'',hidden:false,disabled:false,dataset:{},style:{},title:'',addEventListener(e,f){this[e]=f;}});return nodes.get(id);},
    addEventListener(e,f){listeners[e]=f;}};
  const errors=[],asked=[];
  const native={call:async(m,a)=>{calls.push([m,a]);if(extra.call)return extra.call(m,a);if(m==='applicationList')return {apps:APPS,warnings:[]};assert.fail(m);},on(){}};
  const ui=ManagementUI.create({document,native,confirm:q=>{asked.push(q);return true;},alert:x=>errors.push(x),notify(){},isBusy:()=>false,onBusy(){},onResult(){}});
  const click=sel=>listeners.click({target:{closest:s=>s===sel.selector?{dataset:sel.dataset}:null}});
  return {...ui,nodes,listeners,calls,errors,asked,click,html:id=>nodes.get(id).innerHTML};
}
test('the apps page is a list of inspectable rows with app size, version and status',async()=>{
  const p=appsView();await p.open('apps');
  const html=p.html('appRows');
  assert.match(html,/class="app-row/);
  assert.equal((html.match(/data-app-preview="/g)||[]).length,2);
  assert.match(html,/app-icon/);
  const text=plain(html);
  assert.match(text,/Pixel Editor/);assert.match(text,/Orbit Notes/);assert.match(text,/420(\.0)? MB|420 MB/);
  assert.doesNotMatch(text,/com\.demo|\/Applications/);
  assert.match(text,/版本 2\.4/); assert.match(text,/查看卸载内容/);
  assert.match(html,/title="[^"]*com\.demo\.editor[^"]*"/,'bundle id sits in the hover title');
  assert.match(text,/正在运行/);
  assert.match(html,/class="app-row[^"]*blocked/);
});
test('the apps summary is a count, not a sentence, and loading shows a spinner',async()=>{
  let release;const p=appsView({call:async()=>new Promise(r=>release=r)});
  const pending=p.loadApps();
  assert.match(p.html('appRows'),/class="ring"/);assert.doesNotMatch(plain(p.nodes.get('appSummary').textContent),/[。，；：…]/);
  release({apps:APPS,warnings:[]});await pending;
  assert.match(p.nodes.get('appSummary').textContent,/^2( \/ 2)?$/);
});
test('clicking a card opens the existing preview with related files and the uninstall button',async()=>{
  const preview={token:'t',app:APPS[0],notices:['关联目录不可安全读取，已跳过：/x'],parts:[
    {role:'bundle',entry:{id:'p1',title:'应用本体',path:'/Applications/Pixel Editor.app',size:400e6,evidence:'按精确应用标识匹配',selectable:true,defaultChecked:true}},
    {role:'data',entry:{id:'p2',title:'应用数据',path:'/Users/u/Library/Application Support/x',size:20e6,evidence:'可能包含文档',selectable:true,defaultChecked:false}}]};
  const p=appsView({call:async(m)=>m==='applicationList'?{apps:APPS,warnings:[]}:preview});
  await p.open('apps');p.click({selector:'[data-app-preview]',dataset:{appPreview:'a'}});for(let i=0;i<3;i++)await new Promise(r=>setImmediate(r));
  assert.equal(p.calls.at(-1)[0],'applicationPreview');assert.deepEqual(p.calls.at(-1)[1],{id:'a'});
  assert.equal(p.nodes.get('appPreview').hidden,false);
  const parts=p.html('previewParts');
  assert.match(parts,/应用本体/);assert.match(parts,/data-uninstall-part="p1"/);assert.match(parts,/data-management-reveal/);
  const visible=plain(parts);
  assert.doesNotMatch(visible,/按精确应用标识匹配|可能包含文档/,'evidence moved into the hover title');
  assert.match(parts,/title="[^"]*按精确应用标识匹配/);
  assert.match(p.nodes.get('uninstallRun').textContent,/移入废纸篓/);
  assert.equal(p.nodes.get('uninstallRun').disabled,false);
  assert.match(p.html('previewNotices'),/<summary[^>]*>[^<]*1[^<]*<\/summary>/,'skipped-directory notices are folded behind a count');
});
test('uninstall asks with the unchanged confirmation text and only then calls native',async()=>{
  const preview={token:'t',app:APPS[0],notices:[],parts:[{role:'bundle',entry:{id:'p1',title:'应用本体',path:'/x',size:400e6,selectable:true,defaultChecked:true}},{role:'data',entry:{id:'p2',title:'数据',path:'/y',size:20e6,selectable:true,defaultChecked:false}}]};
  let uninstall;
  const p=appsView({call:async(m,a)=>{if(m==='applicationList')return {apps:APPS,warnings:[]};if(m==='applicationPreview')return preview;if(m==='applicationUninstall'){uninstall=a;return {outcomes:[{id:'p1',ok:true}],freed:0,trashed:400e6};}assert.fail(m);}});
  await p.open('apps');await p.previewApp('a');
  const M=require('../web/management-core.js');
  await p.runUninstall();
  assert.deepEqual(p.asked,[M.uninstallConfirm('Pixel Editor',{count:1,dataCount:0,bytes:400e6,ids:['p1']})]);
  assert.deepEqual(uninstall,{token:'t',ids:['p1']});
});
test('the apps page has no visible explanatory paragraph; the old blurb is inside 详情',()=>{
  const html=appsHtml(),up=visibleOnly11(html);
  assert.doesNotMatch(up,/<p\b(?![^>]*\bid=)[^>]*>/,'only id-bearing status lines may be visible');
  assert.doesNotMatch(html,/<details[^>]*\sopen[\s>]/);
  assert.match(html,/<details class="set-more"><summary>详情<\/summary>/);
  assert.match(html,/把已选内容移入废纸篓/);assert.doesNotMatch(up,/把已选内容移入废纸篓/);
  assert.match(up,/<h1>应用管理<\/h1>/);
  for(const id of ['refreshApps','appSearch','appFilter','appSort','appRows','appPreview','uninstallRun'])assert.match(html,new RegExp(`id="${id}"`),id);
});

test('the app initial is the first character, not the first UTF-16 unit',async()=>{
 const p=view(async()=>({apps:[{id:'x',title:'\u{1D54F} Lab',bundleID:'com.x',path:'/Applications/X.app',size:1e6},{id:'y',title:'微信',bundleID:'com.y',path:'/Applications/Y.app',size:1e6}],warnings:[]}));
 await p.loadApps();
 const html=p.nodes.get('appRows').innerHTML;
 assert.match(html,/aria-hidden="true">\u{1D54F}<\/span>/u);assert.match(html,/aria-hidden="true">微<\/span>/);
});
