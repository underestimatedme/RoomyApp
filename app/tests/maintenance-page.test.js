const test=require('node:test'),assert=require('node:assert/strict');
const UI=require('../web/maintenance-ui.js');
function page(call){const nodes=new Map(),events={};const doc={getElementById(id){if(!nodes.has(id))nodes.set(id,{innerHTML:'',textContent:'',hidden:false,disabled:false,value:'',addEventListener(n,f){this[n]=f;}});return nodes.get(id);}};
 let scans=0;const ui=UI.create({document:doc,native:{call,on(n,f){events[n]=f;}},onRescan:()=>scans++});return {ui,doc,events,scans:()=>scans};}
test('permission recheck reports actual state without silently triggering cleanup or scan',async()=>{
 const calls=[];const p=page(async m=>{calls.push(m);return {entries:[{title:'WeChat',path:'/sample',state:'denied',detail:'permission required'}],warnings:[]};});
 await p.ui.open();assert.match(p.doc.getElementById('permissionRows').innerHTML,/需要授权/);assert.equal(p.scans(),0);
 await p.doc.getElementById('permissionRescan').click();assert.equal(p.scans(),1);assert.ok(calls.every(m=>m==='maintenancePermissions'));
});
test('returning from settings refreshes permissions and stale replies cannot replace newer status',async()=>{
 let resolves=[];const p=page(m=>m==='maintenancePrivacySettings'?Promise.resolve({opened:true}):new Promise(r=>resolves.push(r)));
 const first=p.ui.refreshPermissions(),second=p.ui.refreshPermissions();resolves[1]({entries:[{title:'app',state:'readable',path:'p',detail:'ok'}]});await second;
 resolves[0]({entries:[{title:'app',state:'denied',path:'p',detail:'old'}]});await first;
 assert.equal(p.ui.state.permissions[0].state,'readable');await p.ui.openSettings();p.events.maintenanceReturned();assert.equal(resolves.length,3);assert.equal(p.scans(),0);
 resolves[2]({entries:[]});
});
test('growth history renders incomplete and first-baseline states without fake savings',async()=>{
 const p=page(async()=>[{rootPath:'/fixture',status:'incomparable',reason:'读取不完整',rows:[]}]);
 await p.doc.getElementById('growthRefresh').click();assert.match(p.doc.getElementById('growthRows').innerHTML,/读取不完整/);assert.doesNotMatch(p.doc.getElementById('growthRows').innerHTML,/较上次/);
});
test('the growth event lists every completed root and reports storage errors',()=>{
 const notes=[];const p=page(async()=>[]);
 const ui2=UI.create({document:p.doc,native:{call:async()=>[],on(n,f){p.events[n]=f;}},notify:m=>notes.push(m),onRescan(){}});
 p.events.spaceGrowth({generation:3,reports:[{rootPath:'/h',status:'compared',currentAllocatedBytes:5e9,deltaBytes:2e9,shouldRemind:true,rows:[]},{rootPath:'/Library',status:'baseline',rows:[]}]});
 const choices=p.doc.getElementById('growthScope').innerHTML;assert.match(choices,/value="\/h"/);assert.match(choices,/value="\/Library"/);assert.match(notes.join(),/空间增长/);
 p.events.spaceGrowth({generation:4,reports:[],error:'磁盘已满'});assert.match(notes.join(),/磁盘已满/);
});
test('the old disk view and its bridge calls are gone from the page',()=>{
 const fs=require('node:fs'),path=require('node:path');
 const text=['index.html','management-ui.js','management-core.js'].map(f=>fs.readFileSync(path.join(__dirname,'../web',f),'utf8')).join('\n');
 for(const gone of ['diskView','diskStart','diskCancel','diskBrowse','diskScopes','diskEvent','找占用'])assert.ok(!text.includes(gone),gone);
});
test('removed features leave no trace in the page source',()=>{
 const html=require('node:fs').readFileSync(require('node:path').join(__dirname,'../web/index.html'),'utf8');
 for(const gone of ['maintenanceUpdates','maintenanceStartup','maintenanceArchive','应用更新','启动项目','项目归档'])assert.ok(!html.includes(gone),gone);
});

// Settings panels and their disclosures.
const fs10=require('node:fs'),path10=require('node:path');
const HTML10=fs10.readFileSync(path10.join(__dirname,'../web/index.html'),'utf8');
const settingsHtml=()=>HTML10.match(/<section id="settingsView"[\s\S]*?<\/section>\s*(?=<\/div><\/main>)/)?.[0]||HTML10.match(/<section id="settingsView"[\s\S]*$/)[0];
// 去掉所有 <details>…</details>（含嵌套），剩下的就是默认可见的部分
function visibleOnly(html){let out='',depth=0;for(const part of html.split(/(<details\b[^>]*>|<\/details>)/)){if(/^<details\b/.test(part))depth++;else if(part==='</details>')depth--;else if(depth===0)out+=part;}return out;}
const blockHtml=title=>{const html=settingsHtml();const start=html.indexOf(`<h2 class="set-title">${title}</h2>`);assert.ok(start>=0,title);const from=html.lastIndexOf('<section',start);let depth=0,i=from;const re=/<(\/?)section\b/g;re.lastIndex=from;let m;while((m=re.exec(html))){depth+=m[1]?-1:1;if(depth===0){i=m.index;break;}}return html.slice(from,i);};
test('settings groups language, permissions, habits, schedules, protection, author and updates',()=>{
 const html=settingsHtml();
 assert.deepEqual([...html.matchAll(/<h2 class="set-title">([^<]*)<\/h2>/g)].map(m=>m[1]),
   ['语言 / Language','扫描权限','我的习惯','定时扫描与容量提醒','保护清单','作者的其他产品','关于与更新']);
 assert.match(html,/<h1>设置<\/h1>/);
 const language=visibleOnly(blockHtml('语言 / Language'));
 for(const choice of ['auto','zh-Hans','en'])assert.match(language,new RegExp('value="'+choice+'"'));
});
test('settings disclosures start closed while primary controls remain available',()=>{
 assert.doesNotMatch(settingsHtml(),/<details[^>]*\sopen[\s>]/);
 for(const title of ['扫描权限','我的习惯','定时扫描与容量提醒','保护清单','作者的其他产品','关于与更新']){
  const block=blockHtml(title);
  assert.match(block,/<details class="set-more"><summary>[^<]+<\/summary>/);
  assert.match(visibleOnly(block),/<h2 class="set-title">/);
 }
});
test('scan permission block: primary rescan button up front, privacy settings and code roots inside 详情',()=>{
 const b=blockHtml('扫描权限'),up=visibleOnly(b);
 assert.match(up,/id="permissionRescan"/);assert.match(up,/id="permissionStatus"/);
 for(const id of ['permissionSettings','permissionCheck','permissionRows','codeRootPath','codeRootAdd','codeRootChoose','codeRootManual','codeRootAutomatic'])
  {assert.match(b,new RegExp(`id="${id}"`),id);assert.doesNotMatch(up,new RegExp(`id="${id}"`),id);}
 assert.match(b,/完全磁盘访问/);
});
test('my habits block merges learning switch, learning records and tier adjustments',()=>{
 const b=blockHtml('我的习惯'),up=visibleOnly(b);
 assert.match(up,/id="preferencesEnabled"/);assert.match(up,/id="preferencesStatus"/);
 for(const id of ['preferencesRefresh','preferencesReset','preferencesRows','tierRows','tierReset','tierHistory'])
  {assert.match(b,new RegExp(`id="${id}"`),id);assert.doesNotMatch(up,new RegExp(`id="${id}"`),id);}
 assert.doesNotMatch(settingsHtml(),/本地偏好学习|<h2[^>]*>档位调整/);
});
test('scheduling exposes rules and pending work while history and system controls are folded',()=>{
 const b=blockHtml('定时扫描与容量提醒'),up=visibleOnly(b);
 assert.match(up,/id="automationEnable"/);assert.match(up,/id="automationState"/);
 for(const id of ['automationForm','automationRules','automationPending','automationReminder'])assert.match(up,new RegExp('id="'+id+'"'));
 for(const id of ['automationHistory','automationRefresh','automationSettings'])
  {assert.match(b,new RegExp(`id="${id}"`),id);assert.doesNotMatch(up,new RegExp(`id="${id}"`),id);}
 assert.match(b,/id="automationPanel"/);
});
test('protection list lives in settings; the standalone page and its entry are gone',()=>{
 const b=blockHtml('保护清单');
 assert.match(b,/id="protectionRows"/);assert.match(visibleOnly(b),/id="protectionCount"/);assert.doesNotMatch(visibleOnly(b),/id="protectionRows"/);
 assert.match(b,/id="protectionAdd"/);assert.match(b,/data-protect-add/);
 assert.doesNotMatch(HTML10,/protectionView|openProtection|data-view="protection"|setView\('protection'\)|view === 'protection'/);
});
test('about panel shows free access and version information with update controls in its disclosure',()=>{
 const b=blockHtml('关于与更新'),up=visibleOnly(b);
 assert.match(up,/id="licenseRefresh"/);assert.match(up,/id="licenseStatus"/);
 assert.match(up,/完整免费/);assert.doesNotMatch(b,/licenseToken|licenseActivate/);
 for(const id of ['roomyUpdateCheck','roomyUpdateAutomatic','roomyUpdateStatus'])
  {assert.match(b,new RegExp(`id="${id}"`),id);assert.doesNotMatch(up,new RegExp(`id="${id}"`),id);}
 assert.doesNotMatch(settingsHtml(),/Roomy 许可|Roomy 更新/);
});
test('permission status line is a short word; the long guide text is static inside 详情',async()=>{
 const p=page(async()=>({entries:[{title:'a',path:'/a',state:'denied',detail:'d'},{title:'b',path:'/b',state:'readable',detail:'d'}],warnings:[]}));
 await p.ui.open();
 const status=p.doc.getElementById('permissionStatus').textContent;
 assert.ok(status.length<=12,status);assert.match(status,/1/);
 const ok=page(async()=>({entries:[{title:'b',path:'/b',state:'readable',detail:'d'}],warnings:[]}));
 await ok.ui.open();assert.ok(ok.doc.getElementById('permissionStatus').textContent.length<=12);
});

// Space analysis scopes and history.
const growthHtml=()=>HTML10.match(/<section id="growthView"[\s\S]*?<\/section>/)[0];
const plain11=html=>String(html).replace(/<svg[\s\S]*?<\/svg>/g,' ').replace(/<[^>]*>/g,' ').replace(/&lt;/g,'<').replace(/&gt;/g,'>').replace(/&amp;/g,'&').replace(/\s+/g,' ').trim();
const GB=1024**3;
const rep=(rootPath,extra={})=>({status:'compared',rootPath,currentAllocatedBytes:10*GB,previousAllocatedBytes:8*GB,deltaBytes:2*GB,shouldRemind:false,snapshotCount:2,rows:[],...extra});
function growthPage(call=async()=>[],opts={}){
 const nodes=new Map(),events={};
 const doc={getElementById(id){if(!nodes.has(id))nodes.set(id,{innerHTML:'',textContent:'',hidden:false,disabled:false,value:'',title:'',addEventListener(n,f){this[n]=f;}});return nodes.get(id);}};
 const notes=[];const ui=UI.create({document:doc,native:{call,on(n,f){events[n]=f;}},notify:m=>notes.push(m),...opts});
 return {ui,doc,events,notes,html:()=>doc.getElementById('growthRows').innerHTML};
}
function selectRoot(p,root){
 const scope=p.doc.getElementById('growthScope');
 assert.ok(scope.innerHTML.includes('value="'+root+'"'), 'scope is available: '+root);
 scope.change({target:{value:root}});
 return p.html();
}

test('the growth scope selector displays one root at a time and preserves signed net changes',async()=>{
 const p=growthPage(async()=>[rep('/Users/me',{deltaBytes:4*GB}),rep('/opt/data',{deltaBytes:-GB}),rep('/Library')]);
 await p.ui.loadGrowth();
 assert.equal((p.doc.getElementById('growthScope').innerHTML.match(/<option /g)||[]).length,3);
 assert.match(p.html(),/data-growth-root="\/Users\/me"/);
 assert.match(p.html(),/class="up">\+4 GB/);
 const other=selectRoot(p,'/opt/data');
 assert.equal((other.match(/data-growth-root="/g)||[]).length,1);
 assert.match(other,/class="down">−1 GB/);
});

test('the first snapshot shows a baseline without claiming a size change',async()=>{
 const p=growthPage(async()=>[rep('/Library',{status:'baseline',rows:[{path:'/Library/Caches',currentAllocatedBytes:GB}]})]);
 await p.ui.loadGrowth();
 assert.match(p.html(),/已建立基线/);
 assert.match(p.html(),/净变化<\/span><b class="flat">—/);
 assert.match(p.html(),/当前目录大小/);
 assert.doesNotMatch(p.html(),/growth-bar-fill/);
});

test('changed directories show scaled growth and collapsed reductions with a usable Finder path',async()=>{
 const rows=[{path:'/sample/Large',kind:'changed',deltaBytes:4*GB,currentAllocatedBytes:6*GB},
  {path:'/sample/Small',kind:'added',deltaBytes:GB,currentAllocatedBytes:GB},
  {path:'/other/removed',kind:'removed',deltaBytes:-2*GB},{path:'/sample/unchanged',kind:'unchanged',deltaBytes:0}];
 const calls=[];
 const p=growthPage(async(method,args)=>{calls.push([method,args]);return [rep('/sample',{rows})];});
 await p.ui.loadGrowth();
 const html=p.html();
 assert.match(html,/title="\/sample\/Large"[\s\S]*?width:100%/);
 assert.match(html,/title="\/sample\/Small"[\s\S]*?width:25%/);
 assert.match(plain11(html),/2 GB → 6 GB/);
 assert.doesNotMatch(html,/unchanged/);
 assert.match(html,/<details class="growth-more"><summary>减少的目录 1 个/);
 assert.match(html,/data-reveal="\/other"/);
 p.doc.getElementById('growthRows').click({target:{closest:()=>({dataset:{reveal:'/other'}})}});
 assert.deepEqual(calls.at(-1),['reveal',{path:'/other'}]);
});

test('skipped roots report why and mark previous measurements as old',async()=>{
 const p=growthPage(async()=>[rep('/Users/me')]);
 await p.ui.loadGrowth();
 p.events.spaceGrowth({reports:[],skipped:[{root:'/Library',reason:'读取失败'},{root:'/Users/me',reason:'不完整'}]});
 assert.match(p.html(),/不完整[\s\S]*旧记录/);
 assert.match(selectRoot(p,'/Library'),/本次未完成：读取失败/);
 assert.doesNotMatch(p.html(),/旧记录/);
 p.events.spaceGrowth({reports:[]});
 assert.match(p.html(),/data-growth-root="\/Users\/me"/);
 assert.doesNotMatch(p.html(),/未完成|旧记录/);
});

test('a growth event merges changed roots and a stale event cannot replace newer history',async()=>{
 const p=growthPage(async()=>[rep('/Users/me'),rep('/opt/data')]);
 await p.ui.loadGrowth();
 p.events.spaceGrowth({reports:[rep('/Users/me',{deltaBytes:5*GB,capturedAt:'2026-10-31T12:00:00Z'})]});
 p.events.spaceGrowth({reports:[rep('/Users/me',{deltaBytes:GB,capturedAt:'2026-10-30T12:00:00Z'})]});
 assert.match(p.html(),/\+5 GB/);assert.match(selectRoot(p,'/opt/data'),/\+2 GB/);
});

test('read-only growth remains available during another settings action or cleanup',async()=>{
 let release;
 const p=growthPage(async method=>{
   if(method==='maintenanceAbout')return new Promise(resolve=>{release=resolve;});
   assert.equal(method,'maintenanceGrowth');return [rep('/sample')];
 });
 const slow=p.doc.getElementById('licenseRefresh').click();
 await p.ui.loadGrowth();assert.match(p.html(),/data-growth-root/);
 release({version:'0.2.0'});await slow;
 const busy=growthPage(async()=>[rep('/sample')],{isBusy:()=>true});
 await busy.ui.loadGrowth();assert.match(busy.html(),/data-growth-root/);
});

test('growth refresh disables while loading and distinguishes empty history from an error',async()=>{
 let release;
 const p=growthPage(()=>new Promise(resolve=>{release=resolve;}));
 assert.match(p.html(),/<svg/);
 const pending=p.ui.loadGrowth();
 assert.equal(p.doc.getElementById('growthRefresh').disabled,true);assert.match(p.html(),/class="ring"/);
 release([]);await pending;
 assert.equal(p.doc.getElementById('growthRefresh').disabled,false);
 assert.match(p.html(),/还没有空间记录/);assert.doesNotMatch(p.html(),/class="ring"/);
 const failed=growthPage(async()=>{throw Error('磁盘不可用');});await failed.ui.loadGrowth();
 assert.match(failed.html(),/读取失败：磁盘不可用/);assert.match(failed.notes.join(),/磁盘不可用/);
});

test('the analysis page separates read-only refresh from a requested deep scan',()=>{
 const html=growthHtml();
 assert.match(html,/<h1>空间分析<\/h1>/);
 for(const id of ['growthRefresh','growthDeep','growthScope','growthRows','dailyDisk'])assert.ok(html.includes('id="'+id+'"'));
 assert.match(html,/打开页面只读已有记录/);
 assert.match(html,/<details[^>]*id="growthHelp"><summary>统计说明<\/summary>/);
 assert.match(html,/不等于清理释放量/);assert.doesNotMatch(visibleOnly(html),/不等于清理释放量/);
});

test('demo growth identifies itself and previews growth, reductions, a baseline, and incomplete collection',async()=>{
 const p=growthPage(undefined,{native:null});
 await p.ui.loadGrowth();
 assert.match(p.html(),/演示数据/);assert.match(p.html(),/growth-bar-fill/);
 assert.match(selectRoot(p,'/Applications'),/减少的目录/);
 assert.match(selectRoot(p,'/Library'),/已建立基线/);
 assert.match(selectRoot(p,'/Volumes/Backup'),/本次未完成/);
});

test('narrow view stacks metrics and gives the root selector its own row',()=>{
 const css=fs10.readFileSync(path10.join(__dirname,'../web/shell.css'),'utf8');
 const media=css.match(/@media\(max-width:760px\)\{\.growth-head[^\n]*/)[0];
 assert.match(media,/\.growth-metrics\{grid-template-columns:1fr/);
 assert.match(media,/\.growth-scope-bar\{[^}]*flex-direction:column/);
 assert.match(media,/\.growth-scope-bar select\{width:100%/);
});

test('comparison labels identify both dated observations without inventing a missing baseline',async()=>{
 const p=growthPage(async()=>[rep('/sample',{capturedAt:'2026-10-31T12:00:00Z',previousCapturedAt:'2026-10-29T12:00:00Z'})]);
 await p.ui.loadGrowth();assert.match(plain11(p.html()),/上次扫描 10月29日.*本次记录 10月31日/);
 const baseline=growthPage(async()=>[rep('/sample',{status:'baseline',capturedAt:'2026-10-31T12:00:00Z'})]);
 await baseline.ui.loadGrowth();assert.doesNotMatch(plain11(baseline.html()),/上次扫描/);
});

test('daily disk summary shows measured bytes, signed change and forecast with its sample date', async () => {
 const p=page(async () => ({reports: [], disk: {day:'2026-05-10', availableBytes:40*1024**3,
  changeBytes:-2*1024**3, thresholdBytes:20*1024**3, daysToThreshold:10, hasTrend:true}}));
 await p.ui.loadGrowth();
 const row=p.doc.getElementById('dailyDisk');
 assert.equal(row.hidden,false);
 assert.match(row.textContent,/2026-05-10.*40 GiB.*-2 GiB.*10 天.*20 GiB/);
});
