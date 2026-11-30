(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;if(root)root.MaintenanceUI=api;})(typeof globalThis!=='undefined'?globalThis:this,()=>{
 'use strict';
 const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 function create({document,native=null,onRescan=()=>{},isBusy=()=>false,notify=()=>{},confirm=()=>false,onBusy=()=>{},onNavigate=()=>{}}){
  const $=id=>document.getElementById(id),state={permissions:[],permissionError:'',checking:false,request:0,waitingReturn:false};
  function renderPermissions(){
   globalThis.RoomyLanguageUI?.render();
   const labels={readable:l10n('可读取'),denied:l10n('需要授权'),missing:l10n('未发现标准目录'),unsafe:l10n('路径受保护'),error:l10n('读取失败')};
   // 首屏只放一个短状态词；完整解释是详情里的静态说明
   const needs=state.permissions.filter(e=>e.state==='denied'||e.state==='error').length;
   $('permissionStatus').textContent=state.checking?l10n('检查中…'):state.permissionError||(!native?l10n('需在应用内'):needs?l10n`${needs} 项需要授权`:state.permissions.length?l10n('可读取'):'');
   $('permissionStatus').title=state.permissionError||'';
   $('permissionRows').innerHTML=state.permissions.map(e=>`<div class="record-row"><div class="record-head"><strong>${esc(e.title)}</strong><span>${esc(labels[e.state]||l10n('未确认'))}</span></div><p>${esc(e.detail)}</p><p class="path">${esc(e.path)}</p></div>`).join('');
   $('permissionCheck').disabled=state.checking||isBusy();$('permissionRescan').disabled=state.checking||isBusy()||!native;$('permissionSettings').disabled=!native||isBusy();
  }
  async function refreshPermissions(){if(isBusy())return;const request=++state.request;state.checking=true;state.permissionError='';renderPermissions();
   try{const r=native?await native.call('maintenancePermissions'):{entries:[]};if(request!==state.request)return;state.permissions=r.entries||[];state.permissionError=(r.warnings||[]).join('；');}
   catch(e){if(request===state.request)state.permissionError=e.message;}finally{if(request===state.request){state.checking=false;renderPermissions();}}
  }
  async function openSettings(){if(!native||isBusy())return;try{await native.call('maintenancePrivacySettings');state.waitingReturn=true;notify(l10n('在隐私与安全性中为 Roomy 检查访问权限。系统要求重新打开应用时，请按提示操作。'));}catch(e){state.permissionError=e.message;renderPermissions();}}
  $('permissionCheck').addEventListener('click',refreshPermissions);$('permissionSettings').addEventListener('click',openSettings);
  $('permissionRescan').addEventListener('click',async()=>{if(!native||isBusy())return;await refreshPermissions();if(!state.permissionError&&!isBusy())onRescan();});
  if(native)native.on('maintenanceReturned',()=>{if(state.waitingReturn){state.waitingReturn=false;refreshPermissions();}});
  let working=false;
  const bytes=n=>{n=Number(n||0);const units=['B','KB','MB','GB','TB'],i=Math.min(4,Math.max(0,Math.floor(Math.log2(Math.abs(n)||1)/10)));return new Intl.NumberFormat((globalThis.RoomyI18n?.locale || 'zh-CN'),{maximumFractionDigits:1}).format(n/1024**i)+' '+units[i];};
  const bind=(id,fn)=>{const el=$(id);if(el)el.addEventListener('click',fn);};
  const put=(id,html)=>{if($(id))$(id).innerHTML=html;};
  async function action(fn,mutation=false){
   if(working||isBusy())return;
   if(!native){notify(l10n('请在腾地儿原生应用中使用此功能。'));return;}
   working=true;notify('');if(mutation)onBusy(true);if($('maintenanceStatus'))$('maintenanceStatus').textContent=l10n('正在处理…');
   try{await fn();if($('maintenanceStatus'))$('maintenanceStatus').textContent=l10n('已完成');}
   catch(e){if($('maintenanceStatus'))$('maintenanceStatus').textContent=e.message;notify(e.message);}
   finally{working=false;if(mutation)onBusy(false);}
  }
 // ---- 空间分析：一个扫描范围一条记录，先看净变化和增长 Top5；减少目录收进 details ----
 const growth={reports:[],skipped:[],loading:false,loaded:false,request:0,selectedRoot:'',error:''};
 const footprint={data:null,loading:false,error:''};
 // 深度目录统计是按需的：打开这一页只读已有记录，不自动遍历；只有点「更新空间分析」才请求一次。
 // phase 跟原生同一套说法：idle（这一代还没统计）/queued/running/ready/failed/expired
 const overview={phase:'',generation:0,startedAt:null,finishedAt:null,message:'',hint:'',loading:false,ticket:0};
 const spinner='<div class="page-empty"><span class="page-spinner" aria-hidden="true"><svg class="ring" viewBox="0 0 48 48"><circle class="ring-track" cx="24" cy="24" r="20"/><circle class="ring-arc" cx="24" cy="24" r="20" stroke-dasharray="40 126"/></svg></span></div>';
 const emptyIcon='<div class="page-empty" aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M4 17V9M10 17V5M16 17v-6M22 17H2" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg></div>';
 const emptyGrowth=l10n`${emptyIcon}<p class="growth-none">还没有空间记录。完成一次清理扫描后查看变化。</p>`;
 const tilde=p=>String(p).replace(/^\/Users\/[^/]+(?=\/|$)/,'~');
 const statusWord={measured:l10n('已统计'),partial:l10n('部分读取'),unknown:l10n('未知'),missing:l10n('未发现')};
 const known=n=>typeof n==='number'&&isFinite(n);
 const pad2=n=>String(n).padStart(2,'0');
 const fmtDate=iso=>{if(!iso)return'';const d=new Date(iso);return Number.isNaN(d.getTime())?'':l10n`${d.getMonth()+1}月${d.getDate()}日 ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;};
 const daysSince=iso=>{const d=new Date(iso||0);return Number.isNaN(d.getTime())?0:(Date.now()-d.getTime())/86400e3;};
 const revealBtn=(path,label,text)=>l10n`<button type="button" class="link-btn" data-reveal="${esc(path)}" aria-label="在 Finder 中显示 ${esc(tilde(label||path))}">${text||l10n('在 Finder 中显示')}</button>`;
 const parentOf=p=>{const s=String(p||'').replace(/\/+$/,''),i=s.lastIndexOf('/');return i>0?s.slice(0,i):'/';};
 const basename=p=>{const s=String(p||'').replace(/\/+$/,''),i=s.lastIndexOf('/');return i>=0?(s.slice(i+1)||s):s;};
 const knownRows=r=>(Array.isArray(r.rows)?r.rows:[]).filter(x=>x&&x.path);
 const isCompared=r=>!!r&&r.status==='compared';
 const isNewer=(a,b)=>{
  const ta=Date.parse(a.capturedAt||'')||0,tb=Date.parse(b.capturedAt||'')||0;
  if(ta!==tb)return ta>tb;
  const rank=r=>r.status==='compared'?3:r.status==='baseline'?2:r.status==='incomparable'?1:0;
  return rank(a)>=rank(b);
 };
 // 同一 root 可能留着旧策略的多条记录：只认最新的一条，避免把历史重复相加或画两次
 const latestReports=()=>{
  const map=new Map();
  for(const r of growth.reports){if(!r||!r.rootPath)continue;const prev=map.get(r.rootPath);if(!prev||isNewer(r,prev))map.set(r.rootPath,r);}
  return [...map.values()];
 };
 const skippedMap=()=>new Map(growth.skipped.map(x=>[x.root,x.reason||l10n('本次未记录')]));
 const scopeRoots=()=>{
  const map=new Map(latestReports().map(r=>[r.rootPath,r]));
  for(const s of growth.skipped){if(s&&s.root&&!map.has(s.root))map.set(s.root,{rootPath:s.root,status:'skipped'});}
  return [...map.values()];
 };
 const rootRank=r=>{
  const p=String(r.rootPath||'');
  if(/^\/Users\/[^/]+$/.test(p))return 0;
  if(p==='/Users')return 1;
  if(p.startsWith('/Users/'))return 2;
  return 3;
 };
 const positiveRows=r=>isCompared(r)?knownRows(r).filter(x=>known(x.deltaBytes)&&Number(x.deltaBytes)>0):[];
 const negativeRows=r=>isCompared(r)?knownRows(r).filter(x=>known(x.deltaBytes)&&Number(x.deltaBytes)<0):[];
 const largestDirs=r=>knownRows(r).filter(x=>known(x.currentAllocatedBytes))
  .slice().sort((a,b)=>(b.currentAllocatedBytes||0)-(a.currentAllocatedBytes||0)||(a.path<b.path?-1:1)).slice(0,5);
 const previousBytes=x=>known(x.previousAllocatedBytes)?Number(x.previousAllocatedBytes)
  :known(x.currentAllocatedBytes)&&known(x.deltaBytes)?Number(x.currentAllocatedBytes)-Number(x.deltaBytes):null;
 const eventWord=value=>{
  if(value&&typeof value==='object')value=value.kind||value.type||value.event||value.source||'';
  const text=String(value||'').toLowerCase();
  if(/clean|trash|purge|清理/.test(text))return l10n('清理');
  if(/scan|扫描/.test(text))return l10n('扫描');
  if(/record|记录/.test(text))return l10n('记录');
  return '';
 };
 function comparisonLine(r,skipReason){
  if(skipReason){
   if(r.status==='skipped')return l10n`本次未完成：${skipReason}`;
   const old=fmtDate(r.capturedAt)||l10n('上次');
   return l10n`本次未完成（${skipReason}），以下为 ${old} 旧记录`;
  }
  if(r.status==='baseline')return l10n('已建立基线，下次扫描后查看变化');
  if(!isCompared(r))return l10n`本次未能比较${r.reason?`：${r.reason}`:''}`;
 const prev=fmtDate(r.previousCapturedAt),cur=fmtDate(r.capturedAt);
 const prevWord=eventWord(r.previousEvent)||l10n('扫描'),curWord=eventWord(r.event)||l10n('记录');
 if(!prev||!cur)return `${prev?l10n`上次${prevWord} ${prev}`:l10n('缺少上次记录日期')}${cur?l10n` → 本次${curWord} ${cur}`:l10n('；本次记录日期未知')}`;
 return l10n`上次${prevWord} ${prev} → 本次${curWord} ${cur}`;
 }
 const metric=(label,value,cls='')=>`<div class="growth-metric"><span>${label}</span><b class="${cls}">${value}</b></div>`;
 function metricsHtml(r){
  const compared=isCompared(r),delta=compared&&known(r.deltaBytes)?Number(r.deltaBytes):null;
  const positives=positiveRows(r);
  const biggest=positives.slice().sort((a,b)=>Number(b.deltaBytes)-Number(a.deltaBytes)||(a.path<b.path?-1:1))[0];
  const net=delta===null?'—':delta>0?`+${bytes(delta)}`:delta<0?`−${bytes(-delta)}`:'0 B';
  const count=compared?l10n`${positives.length} 个`:'—';
  const top=biggest?`${esc(basename(biggest.path))} · +${esc(bytes(Number(biggest.deltaBytes)))}`:'—';
  return `<div class="growth-metrics">${metric(l10n('净变化'),net,delta>0?'up':delta<0?'down':'flat')}${metric(l10n('增长目录'),count)}${metric(l10n('最大增长'),top)}</div>`;
 }
 function barChart(r){
  const all=positiveRows(r).slice().sort((a,b)=>Number(b.deltaBytes)-Number(a.deltaBytes)||(a.path<b.path?-1:1));
  const rows=all.slice(0,5);
  if(!rows.length)return isCompared(r)?l10n('<p class="growth-none">这次没有增长的目录。</p>'):'';
  const max=Math.max(...rows.map(x=>Number(x.deltaBytes)),1);
  return l10n`<div class="growth-chart" role="list" aria-label="增长最多的目录">${rows.map(x=>{
   const delta=Number(x.deltaBytes),pct=Math.max(0,Math.min(100,Math.round(delta/max*100)));
   const before=previousBytes(x),after=known(x.currentAllocatedBytes)?Number(x.currentAllocatedBytes):null;
   const range=before!==null&&after!==null?`${bytes(before)} → ${bytes(after)}`:after!==null?l10n`当前 ${bytes(after)}`:l10n('大小未知');
   return `<div class="growth-bar-row" role="listitem">
      <div class="growth-bar-head"><span class="growth-bar-name" title="${esc(tilde(x.path))}">${esc(basename(x.path))}</span><b class="up">+${esc(bytes(delta))}</b></div>
      <div class="growth-bar-track" aria-hidden="true"><span class="growth-bar-fill" style="width:${pct}%"></span></div>
      <div class="growth-bar-meta"><span>${esc(range)}</span>${revealBtn(x.path)}</div>
    </div>`;
  }).join('')}</div>`;
 }
 function reducedDirs(r){
  const all=negativeRows(r).slice().sort((a,b)=>Number(a.deltaBytes)-Number(b.deltaBytes));
  if(!all.length)return '';
  const rows=all.slice(0,20),more=all.length>rows.length?l10n`<p class="growth-none">还有 ${all.length-rows.length} 个减少的目录未列出。</p>`:'';
  return l10n`<details class="growth-more"><summary>减少的目录 ${all.length} 个</summary><ul class="growth-reduced">${rows.map(x=>{
   const current=known(x.currentAllocatedBytes)?l10n`当前 ${bytes(x.currentAllocatedBytes)}`:l10n('当前大小未知');
   // 已移除的路径不在原位，Finder 只能打开它原来的父目录
   const reveal=x.kind==='removed'?revealBtn(parentOf(x.path),parentOf(x.path),l10n('打开所在目录')):revealBtn(x.path);
   return `<li><span class="growth-bar-name" title="${esc(tilde(x.path))}">${esc(basename(x.path))}</span><b class="down">−${esc(bytes(Math.abs(Number(x.deltaBytes))))}</b><span>${esc(current)}</span>${reveal}</li>`;
  }).join('')}</ul>${more}</details>`;
 }
 function baselineDirs(r){
  const rows=largestDirs(r);if(!rows.length)return '';
  return l10n`<details class="growth-more"><summary>当前目录大小</summary><ul class="growth-current">${rows.map(x=>
   `<li><span class="growth-bar-name" title="${esc(tilde(x.path))}">${esc(basename(x.path))}</span><b>${esc(bytes(x.currentAllocatedBytes))}</b>${revealBtn(x.path)}</li>`).join('')}</ul></details>`;
 }
 function growthRow(r,skipReason){
  const root=r.rootPath||'',compared=isCompared(r);
  const current=known(r.currentAllocatedBytes)?l10n`记录占用 ${bytes(r.currentAllocatedBytes)}`:l10n('记录占用未知');
  const cmp=comparisonLine(r,skipReason);
  const stale=!skipReason&&r.capturedAt&&daysSince(r.capturedAt)>7?l10n`记录于 ${fmtDate(r.capturedAt)}，可能已过期`:'';
  const body=compared?`${barChart(r)}${reducedDirs(r)}`:r.status==='baseline'?baselineDirs(r):'';
  return `<div class="growth-row${skipReason?' old':''}" data-growth-root="${esc(root)}">
     <div class="growth-head"><span class="growth-name" title="${esc(tilde(root))}">${esc(tilde(root))}</span><span class="growth-total">${esc(current)}</span></div>
     <p class="growth-cmp ${compared?(Number(r.deltaBytes)>0?'up':Number(r.deltaBytes)<0?'down':'flat'):'flat'}">${esc(cmp)}</p>
     ${metricsHtml(r)}
     ${body}
     ${stale?`<p class="growth-flag">${esc(stale)}</p>`:''}
     ${known(r.currentAllocatedBytes)&&root?`<div class="growth-foot">${revealBtn(root)}</div>`:''}
   </div>`;
 }
 function renderScope(){
  const select=$('growthScope'),bar=$('growthScopeBar'),skip=skippedMap();
  const roots=scopeRoots().sort((a,b)=>rootRank(a)-rootRank(b)||(Date.parse(b.capturedAt||'')||0)-(Date.parse(a.capturedAt||'')||0)||(a.rootPath<b.rootPath?-1:1));
  if(!roots.some(r=>r.rootPath===growth.selectedRoot))growth.selectedRoot=roots[0]?.rootPath||'';
  if(select){
   select.innerHTML=roots.map(r=>`<option value="${esc(r.rootPath)}"${r.rootPath===growth.selectedRoot?' selected':''}>${esc(tilde(r.rootPath))}${skip.has(r.rootPath)?l10n(' · 本次未完成'):''}</option>`).join('');
   select.disabled=roots.length<2;
  }
  if(bar)bar.hidden=!roots.length;
  return roots;
 }
 function renderGrowth(){
   globalThis.RoomyLanguageUI?.render();
  if(!$('growthRows'))return;
  const roots=renderScope();
  if($('growthRefresh'))$('growthRefresh').disabled=growth.loading;
  const preview=!native?l10n('<p class="growth-preview">演示数据，仅用于预览界面。</p>'):'';
  const error=growth.error?l10n`<p class="growth-flag">读取失败：${esc(growth.error)}</p>`:'';
  if(!roots.length){$('growthRows').innerHTML=`${preview}${error}${growth.loading?spinner:emptyGrowth}`;return;}
  const report=latestReports().find(r=>r.rootPath===growth.selectedRoot)||null;
  const skip=skippedMap(),reason=skip.get(growth.selectedRoot)||'';
  $('growthRows').innerHTML=preview+error+(report?growthRow(report,reason):growthRow({rootPath:growth.selectedRoot,status:'skipped'},reason||l10n('本次未记录')));
 }
  // 只读的查询：不占用设置页共用的忙碌标记，也不受清理执行中的限制；后发的请求替换先发的
  // 演示：没有原生桥接时用的样本，一个增长、一个缩小、一个首次记录（含最大目录）、一个本次未记录的根
  const demoGrowth=()=>{const since=new Date(Date.now()-86400e3).toISOString(),now=new Date().toISOString();return{reports:[
   {rootPath:'/Users/demo',status:'compared',capturedAt:now,currentAllocatedBytes:182e9,deltaBytes:6.2e9,shouldRemind:true,previousCapturedAt:since,previousEvent:'scan',event:'cleanup',rows:[
    {path:'/Users/demo/.ollama',deltaBytes:4.1e9,currentAllocatedBytes:9e9,kind:'changed'},{path:'/Users/demo/Library/Developer/Xcode/DerivedData',deltaBytes:1.6e9,currentAllocatedBytes:3e9,kind:'changed'},{path:'/Users/demo/Downloads/installer.dmg',deltaBytes:0.5e9,currentAllocatedBytes:0.5e9,kind:'added'}]},
   {rootPath:'/Applications',status:'compared',capturedAt:now,currentAllocatedBytes:41e9,deltaBytes:-3.1e9,previousCapturedAt:since,previousEvent:'scan',event:'cleanup',rows:[
    {path:'/Applications/Old Editor.app',deltaBytes:-3.1e9,kind:'removed'}]},
   {rootPath:'/Library',status:'baseline',capturedAt:now,currentAllocatedBytes:12.4e9,rows:[
    {path:'/Library/Caches',deltaBytes:0,currentAllocatedBytes:4.2e9,kind:'current'},{path:'/Library/Logs',deltaBytes:0,currentAllocatedBytes:0.9e9,kind:'current'}]}],
   skipped:[{root:'/Volumes/Backup',reason:l10n('本次扫描没有读完，未记录')}]};};
  function renderDisk(disk, warning) {
   const row = $('dailyDisk');
   if (!row) return;
   row.hidden = !native;
   if (!disk) {
    row.textContent = warning || l10n('暂无内置盘每日记录。启用 CLI 后台采样后可查看趋势。');
    return;
   }
   const gib = n => (n / 1073741824).toLocaleString(globalThis.RoomyI18n?.locale || 'zh-CN', {maximumFractionDigits: 1}) + ' GiB';
   const parts = [l10n`${disk.day} 实测可用 ${gib(disk.availableBytes)}`];
   if (disk.changeBytes != null) parts.push(l10n`较上次 ${(disk.changeBytes > 0 ? '+' : '') + gib(disk.changeBytes)}`);
   if (disk.daysToThreshold === 0 && disk.availableBytes <= disk.thresholdBytes) parts.push(l10n`已达 ${gib(disk.thresholdBytes)} 预留线`);
   else if (disk.daysToThreshold != null) parts.push(l10n`按采样时的趋势约 ${disk.daysToThreshold} 天后到达 ${gib(disk.thresholdBytes)}`);
   else parts.push(disk.hasTrend ? l10n('当前趋势无法估算到达预留线的日期') : l10n('趋势需要至少 7 天跨度的有效记录'));
   row.textContent = parts.join(' · ');
  }
 async function loadGrowth(){
  const request=++growth.request;growth.loading=true;growth.error='';renderGrowth();
  try{const r=native?await native.call('maintenanceGrowth'):demoGrowth();if(request!==growth.request)return;
   if(native){renderDisk(r?.disk, r?.diskWarning);growth.reports=Array.isArray(r)?r:Array.isArray(r?.reports)?r.reports:[];if(Array.isArray(r?.skipped))growth.skipped=r.skipped;}
   else{growth.reports=r.reports||[];growth.skipped=r.skipped||[];}
   growth.loaded=true;}
  catch(e){if(request===growth.request){growth.error=e.message;renderDisk(null,e.message);notify(e.message);}}
  finally{if(request===growth.request){growth.loading=false;renderGrowth();}}
 }
  // ---- Roomy 自身占用：只读统计结果，只展示分类和 Finder 入口，没有任何清理按钮 ----
  const demoFootprint=()=>{const now=new Date().toISOString();return{capturedAt:now,appSupportPath:'/Users/demo/Library/Application Support/Roomy',warnings:[],categories:[
   {id:'app',title:l10n('Roomy App 本体'),detail:l10n('应用包本身的大小，包含内置的资源。与下面的应用支持目录分开统计，两者不相加。'),bytes:48e6,status:'measured',fileCount:120,paths:['/Applications/Roomy.app']},
   {id:'index',title:l10n('扫描缓存与索引'),detail:l10n('上一次扫描和清理的结果缓存（last-scan.json、last-cleanup.json），以及完整的扫描索引（*.roomyidx）。这些文件都能重新扫描生成。'),bytes:212e6,status:'measured',fileCount:6,paths:['/Users/demo/Library/Application Support/Roomy']},
   {id:'history',title:l10n('扫描历史与增长记录'),detail:l10n('每次扫描后记下的占用快照（SpaceGrowth）。它保存的是过去的数值，删掉不会重新生成，只会失去可对比的历史。'),bytes:1.8e6,status:'measured',fileCount:2,paths:['/Users/demo/Library/Application Support/Roomy/SpaceGrowth']},
   {id:'config',title:l10n('配置、偏好与许可'),detail:l10n('清理偏好、受保护清单、代码根、后台规则和许可文件。只读取文件大小，不读取里面的内容。'),bytes:24e3,status:'measured',fileCount:3,paths:[]},
   {id:'recovery',title:l10n('恢复与操作记录'),detail:l10n('待恢复的回收站账本和操作记录，用于把清理过的文件找回来。这些记录不在别处有备份，请保留。'),bytes:null,status:'unknown',fileCount:null,paths:[]},
   {id:'other',title:l10n('其他数据'),detail:l10n('Roomy 应用支持目录里其余的数据文件。'),bytes:1.2e6,status:'measured',fileCount:9,paths:[]},
   {id:'support',title:l10n('应用支持目录合计'),detail:l10n('只含 Roomy 自己的应用支持目录，不含 App 本体，也不含用户目录里的其他内容。'),bytes:214e6,status:'measured',fileCount:18,paths:['/Users/demo/Library/Application Support/Roomy']}]};};
 function footprintRow(c){
  const size=known(c.bytes)?bytes(c.bytes):c.status==='missing'?l10n('未发现'):l10n('未知');
  const count=known(c.fileCount)?l10n` · ${c.fileCount} 个文件`:'';
  const paths=(c.paths||[]).slice(0,2).map(p=>revealBtn(p)).join('');
  return l10n`<div class="footprint-row" data-footprint="${esc(c.id)}">
     <div class="footprint-head"><strong>${esc(c.title)}</strong><span class="footprint-size">${esc(size)}</span></div>
     <details class="footprint-more"><summary>说明</summary><p class="footprint-detail">${esc(c.detail)}</p></details>
     <div class="footprint-foot"><span class="footprint-state">${esc(statusWord[c.status]||l10n('未确认'))}${esc(count)}</span>${paths}</div>
   </div>`;
 }
 function renderFootprint(){
   globalThis.RoomyLanguageUI?.render();
  if(!$('footprintRows'))return;
  if($('footprintRefresh'))$('footprintRefresh').disabled=footprint.loading;
  const stamp=footprint.data?fmtDate(footprint.data.capturedAt):'';
  if($('footprintStatus'))$('footprintStatus').textContent=footprint.loading?l10n('统计中…'):footprint.error||(footprint.data?(stamp?l10n`统计于 ${stamp}`:l10n('统计完成')):l10n('展开后统计'));
  const data=footprint.data;
  if(!data){$('footprintRows').innerHTML=footprint.loading?spinner:footprint.error?`<p class="page-note">${esc(footprint.error)}</p>`:'';return;}
  const warnings=(data.warnings||[]).map(w=>`<p class="page-note">${esc(w)}</p>`).join('');
  $('footprintRows').innerHTML=(data.categories||[]).map(footprintRow).join('')+warnings;
 }
  async function loadFootprint(){
   if(!$('footprintRows')||footprint.loading)return;
   footprint.loading=true;footprint.error='';renderFootprint();
   try{footprint.data=native?await native.call('maintenanceFootprint'):demoFootprint();}
   catch(e){footprint.error=l10n('统计失败：')+e.message;}
   finally{footprint.loading=false;renderFootprint();}
  }
  // ---- 更新空间分析：唯一会启动深度遍历的入口（另一个是主页的"按文件夹看"）----
  // 两处请求共用原生那一个任务；这里只显示状态，不自己算，也不重复请求
  function renderOverview(){
   globalThis.RoomyLanguageUI?.render();
   const status=$('growthDeepStatus');
   if($('growthDeep'))$('growthDeep').disabled=overview.loading||overview.phase==='queued'||overview.phase==='running';
   if(!status)return;
   const done=overview.finishedAt?fmtDate(overview.finishedAt):'';
   status.textContent=overview.loading?l10n('正在请求…')
    :overview.phase==='queued'||overview.phase==='running'?l10n('正在统计目录…')
    :overview.phase==='ready'?(done?l10n`已统计于 ${done}`:l10n('目录统计已完成'))
    :overview.phase==='failed'?l10n`统计没有完成：${overview.message||l10n('可以重试')}`
    :overview.hint?overview.hint
    :overview.phase==='expired'?(overview.message||l10n('本次未统计'))
    :'';
   // 没有可用的扫描结果时不假装在统计：给一条回到清理页的导航，由用户自己发起扫描
   const nav=$('growthDeepNav');
   if(nav)nav.hidden=!(overview.hint===l10n('先完成清理扫描')||overview.phase==='expired');
  }
  // 事件只当信号：状态一律用带 ticket 的只读 Status 刷新。乱序或晚到的旧回复直接丢掉，
  // 不会把新一代的 running/ready 覆盖回旧状态；刷新本身不启动遍历。
  async function refreshOverview(){
   if(!native){renderOverview();return;}
   const ticket=++overview.ticket;
   let r=null;
   try{r=await native.call('cleanupOverviewStatus');}
   catch(e){if(ticket===overview.ticket)renderOverview();return;}
   if(ticket!==overview.ticket)return;
   const wasReady=overview.phase==='ready';
   applyOverview(r);renderOverview();
   if(overview.phase==='ready'&&!wasReady&&!growth.loaded&&!growth.loading)loadGrowth();   // 只读历史，不启动新的遍历
  }
  function applyOverview(r){
   if(!r)return;
   overview.phase=String(r.phase||'');overview.generation=Number(r.generation||0);
   overview.startedAt=r.startedAt||null;overview.finishedAt=r.finishedAt||null;
   overview.message=String(r.message||'');overview.hint=String(r.hint||'');
  }
  async function startDeep(){
   if(!native||overview.loading)return;
   // 已经在排队/进行中：按钮虽然禁用了，程序化的再次点击也不能重复启动
   if(overview.phase==='queued'||overview.phase==='running')return;
   if(isBusy()){notify(l10n('清理正在执行，完成后再更新空间分析。'));return;}
   overview.loading=true;overview.hint='';renderOverview();
   const ticket=++overview.ticket;
   try{
    const r=await native.call('cleanupOverviewStart');
    if(ticket!==overview.ticket)return;
    applyOverview(r);
    // 已经有本次结果：直接把记录读回来；其余状态等原生的状态事件来刷新
    if(overview.phase==='ready')await loadGrowth();
   }catch(e){if(ticket===overview.ticket){overview.phase='failed';overview.message=e.message;}}
   finally{if(ticket===overview.ticket)overview.loading=false;renderOverview();}
  }
  renderGrowth();renderFootprint();renderOverview();
  bind('growthRefresh',loadGrowth);bind('footprintRefresh',loadFootprint);
  bind('growthDeep',startDeep);bind('growthDeepNav',()=>onNavigate('cleanup'));
  if($('growthScope'))$('growthScope').addEventListener('change',e=>{growth.selectedRoot=e.target.value||'';renderGrowth();});
  // 自身占用默认收起：只有展开或点“重新统计”才读一次；失败后再展开会重试，成功后重复展开不再请求
  if($('footprintDetails'))$('footprintDetails').addEventListener('toggle',()=>{
   if($('footprintDetails').open&&!footprint.data&&!footprint.loading)loadFootprint();
  });
  const onReveal=e=>{
   const t=e.target&&e.target.closest?e.target.closest('[data-reveal]'):null;if(!t)return;
   if(!native){notify(l10n('请在腾地儿原生应用中使用此功能。'));return;}
   native.call('reveal',{path:t.dataset.reveal}).catch(err=>notify(err.message));
  };
  if($('growthRows'))$('growthRows').addEventListener('click',onReveal);
  if($('footprintRows'))$('footprintRows').addEventListener('click',onReveal);
  if(native)native.on('spaceGrowth',r=>{
   // 空间变化记录只由一次完整的深度统计写入：收到推送就说明这一次统计完成了
   overview.phase='ready';overview.finishedAt=r.finishedAt||r.capturedAt||null;overview.message='';overview.hint='';renderOverview();
   const list=r.reports||(r.report?[r.report]:[]);
   // 事件只带本次写入的根：合并进已有列表；同一 root 的旧事件不能覆盖更新的记录
   for(const x of list){const i=growth.reports.findIndex(y=>y.rootPath===x.rootPath);if(i>=0){if(isNewer(x,growth.reports[i]))growth.reports[i]=x;}else growth.reports.push(x);}
   growth.loaded=true;
   growth.error='';
   const before=JSON.stringify(growth.skipped);
   growth.skipped=Array.isArray(r.skipped)?r.skipped:[];
   if(list.length||JSON.stringify(growth.skipped)!==before)renderGrowth();
   if(list.some(x=>x.shouldRemind))notify(l10n('本次完整扫描发现空间增长超过 1 GB，可在空间分析中查看。'));
   if(r.error)notify(l10n('空间分析记录未保存：')+r.error);
  });
  // 原生在每次阶段变化时推一次（排队/进行中/完成/失败/作废）：只当作信号去读一次状态，
  // 不重新请求，也不重复启动遍历。页面不会因为一次失败或取消就永远停在"正在统计"。
  if(native)native.on('cleanupOverview',()=>{refreshOverview();});
  async function showAbout(){const r=await native.call('maintenanceAbout');$('licenseStatus').textContent=[r.message,r.version,r.build?'('+r.build+')':''].filter(Boolean).join(' · ');}
  bind('licenseRefresh',()=>action(showAbout));
  async function roomyUpdate(args={}){const r=await native.call('maintenanceRoomyUpdate',args);$('roomyUpdateStatus').textContent=r.message;$('roomyUpdateAutomatic').checked=r.automatic;$('roomyUpdateAutomatic').disabled=!r.configured;}
  bind('roomyUpdateCheck',()=>action(()=>roomyUpdate({check:true})));bind('roomyUpdateAutomatic',()=>action(()=>roomyUpdate({automatic:$('roomyUpdateAutomatic').checked})));
  async function open(){await refreshPermissions();}
  return {state,open,loadGrowth,loadFootprint,refreshPermissions,openSettings,renderPermissions,startDeep,refreshOverview,renderOverview,get busy(){return working||state.checking||growth.loading||footprint.loading||overview.loading||["queued","running"].includes(overview.phase);}};
 }
 return {create};
});

})();
