// Run with Roomy --interaction-probe <absolute path to this file>.
// Exercise the actual production page in WKWebView with controlled bridge events.
const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
const assert = (ok, message) => { if (!ok) throw new Error(message); };
const diskSpace=await native.call('diskSpace');
assert(diskSpace.total>0&&diskSpace.free>=0&&diskSpace.free<=diskSpace.total,'native free-space measurement is valid');
const frame = document.createElement('iframe');
frame.style.cssText = 'position:fixed;inset:0;width:100%;height:100%;border:0;z-index:99999';
const mock = function () {
  window.errors = [];
  addEventListener('error', e => errors.push(e.message));
  addEventListener('unhandledrejection', e => errors.push(String(e.reason)));
  window.alert = message => errors.push(String(message));
  const listeners = {};
  window.report = {version:2,generation:41,sequence:1,complete:false,cached:true,
    layers:[{key:'cache',name:'缓存',items:[{name:'Build Cache',path:'/fixture/a',size:1000,risk:'green',undo:true,rule:'构建缓存',evidence:'缺失时由构建工具重建',note:'首次构建会重新生成缓存',rebuild:'cheap',mtimeDays:95,reclaimEstimate:{kind:'exact',lower:1000,upper:1000}}]}],
    machine:{diskTotal:494384795648,diskUsed:485911736320,diskFree:8473059328},
    diskTree:{path:'/fixture',name:'Fixture',allocatedBytes:400000,children:[
      {path:'/fixture/a',name:'a',allocatedBytes:400000,children:[]}]}};
  window.emit = (name, value) => listeners[name]?.(value);
  window.nextGeneration = 41;
  window.historyItems = [
    {id:'current',scannedAt:'2026-09-27T10:00:00Z',isCurrent:true,revision:'new'},
    {id:'commit-test.roomyidx',scannedAt:'2026-09-26T10:00:00Z',totalBytes:1000,isCurrent:false,revision:'old'}
  ];
  window.comparisonRequests = [];
  window.native = {available:true,on(name, fn){listeners[name]=fn;},async call(name, args){
    if(name==='protectedPaths')return [];
    if(name==='scanHistory')return new Promise(resolve=>{window.resolveHistory=()=>resolve(historyItems)});
    if(name==='compactScanHistory'){historyItems[1].id='commit-test.roomyhist';emit('historyCompressionProgress',{completed:1,total:1,converted:1,failed:0});return {completed:1,total:1,converted:1,failed:0,bytesBefore:10000,bytesAfter:1000,cancelled:false}}
    if(name==='cancelScanHistoryCompaction')return {cancelled:true};
    if(name==='compareScans'){comparisonRequests.push(args);return new Promise(resolve=>{window.resolveComparison=()=>resolve({currentScannedAt:historyItems[0].scannedAt,previousScannedAt:historyItems[1].scannedAt,currentTotalBytes:2000,previousTotalBytes:1000,totalDeltaBytes:1000,increases:[],decreases:[]})})}
    if(name==='lastScan')return report;
    if(name==='scanStart')return new Promise(resolve => {window.resolveStart=()=>resolve({generation:nextGeneration});});
    if(name==='scanCancel'){
      // Completion can arrive before the cancellation acknowledgement.
      emit('scanCancelled',{generation:args.generation});
      return {cancelled:true};
    }
    if(name==='diskSpace')return {total:1000000,free:600000};
    if(name==='trash')return {results:args.paths.map(path=>({path,ok:true,bytes:1000}))};
    if(name==='scanPriorityRendered')return {accepted:true};
    throw new Error('Unexpected bridge call: '+name);
  }};
};
try {
  const html=document.documentElement.outerHTML.replace('<head>',
    `<head><base href="${location.href}"><script>(${mock.toString()})();<\/script>`);
  frame.srcdoc=html;
  document.body.append(frame);
  for(let i=0;i<100&&!frame.contentWindow.resolveStart;i++)await pause(30);
  const w=frame.contentWindow,d=w.document,$=s=>d.querySelector(s);
  assert(w.resolveStart,'production scanStart reached mocked bridge');
  const map=$('#map');
  w.emit('scanSnapshot',w.report); // Events arriving before start response must survive.
  w.resolveStart();await pause(60);
  assert($('#diskList').textContent.includes('494.38 GB'),'disk capacity matches macOS decimal units');
  assert($('#map').dataset.location==='cleanup-root','cleanup candidates are the default map');
  assert($('#candidateBytes').textContent==='1 KB','cleanup total excludes ordinary directory capacity');
  assert($('#selectCaches').disabled,'cached candidates cannot be bulk selected');
  assert(!$('#scanActivity').hidden&&!$('#activityProgress').hidden,'cached report leaves scan visibly running');
  assert(!d.querySelector('.loading'),'cached map remains available');
  assert(!$('#activityProgress').hasAttribute('aria-valuenow'),'no invented percentage');
  const indicator=$('#activityProgress i');
  const before=w.getComputedStyle(indicator).transform;
  await pause(180);
  assert(w.getComputedStyle(indicator).transform!==before,'indeterminate indicator animates');
  w.emit('scanProgress',{generation:41,files:1234,directories:25,path:'/fixture/a'});
  assert($('#activityDetail').textContent.includes('1,234'),'actual file count is visible');
  assert($('#activityPath').textContent==='/fixture/a','current path is visible');
  w.emit('scanSnapshot',{...w.report,cached:false,sequence:2});
  w.emit('scanValidation',{generation:41,trust:'fresh'});
  assert(!$('#activityProgress').hidden,'partial and validation events cannot complete scan');
  w.emit('scanSnapshot',{...w.report,cached:false,complete:true,sequence:3});
  assert($('#activityProgress').hidden&&$('#activityCancel').hidden,'final report ends progress immediately');
  assert($('#reclaimBytes').textContent==='1 KB','final verified candidate exposes reclaim estimate');
  assert($('#candidateList input').disabled===false,'verified candidate exposes explicit checkbox');
  assert($('#candidateList input').checked===false,'no automatic selection');
  $('#candidateList .candidate-detail').click();
  assert($('#inspector').textContent.includes('缺失时由构建工具重建'),'actual evidence visible in inspector');
  assert($('#inspector').textContent.includes('首次构建会重新生成缓存'),'cleanup impact visible');
  assert($('#inspector').textContent.includes('95 天前'),'recorded modification age visible');
  $('#candidateList input').click();
  assert($('#candidateList input').checked,'individual checkbox selects item');
  d.querySelector('[data-filter=selected]').click();
  assert($('#candidateList').children.length===1,'selected filter works');
  $('#clearPicks').click();
  assert($('#candidateList').children.length===0,'clear selection is reversible and updates filter');
  d.querySelector('[data-filter=all]').click();
  $('#selectCaches').click();
  assert(d.querySelectorAll('svg.ui-icon').length>=10,'action icons are present');
  assert($('.cleanup-overview').getBoundingClientRect().height<160,'summary is compact');
  assert($('#mapShell').getBoundingClientRect().height>200,'map retains usable space');
  assert($('#summary').textContent.includes('1 项'),'explicit cache selection fills review shelf');
  $('#directoryMode').click();
  assert($('#summary').textContent.includes('1 项'),'selection survives switching to directory capacity');
  $('#cleanupMode').click();
  const elapsed=$('#activityElapsed').textContent;
  await pause(1100);
  assert($('#activityElapsed').textContent===elapsed,'completed elapsed time freezes');
  w.nextGeneration=42;
  [...d.querySelectorAll('#scanStatus button')].find(b=>b.textContent==='重新扫描').click();
  assert(!d.querySelector('.loading')&&$('#map')===map,'rescan preserves interactive map');
  w.emit('scanSnapshot',{...w.report,complete:true,sequence:99});
  w.resolveStart();await pause(40);
  assert(!$('#activityProgress').hidden,'late previous generation cannot finish rescan');
  $('#activityCancel').click();await pause(40);
  assert($('#activityTitle').textContent.includes('扫描已停止'),'cancel acknowledgement cannot reopen cancelled state');
  assert($('#activityProgress').hidden,'cancel stops progress');
  $('#growthButton').click();
  assert($('.growth-empty').textContent.includes('读取扫描历史'),'history loading stage is visible');
  w.resolveHistory();await pause(30);
  assert($('.history-picker'),'history choices render before comparison finishes');
  assert(!$('.history-picker select').textContent.includes('0 B'),'legacy missing total is not shown as zero');
  assert($('.growth-empty').textContent.includes('正在比较'),'comparison has its own loading stage');
  assert(w.comparisonRequests.length===1&&w.comparisonRequests[0].newerRevision==='new'&&w.comparisonRequests[0].olderRevision==='old','comparison binds to the displayed snapshot revisions');
  w.resolveComparison();await pause(30);
  assert($('.growth-result'),'comparison renders after response');
  [...d.querySelectorAll('[data-growth-sheet] .sheet-foot button')].find(b=>b.textContent==='关闭').click();
  $('#growthButton').click();
  [...d.querySelectorAll('[data-growth-sheet] .sheet-foot button')].find(b=>b.textContent==='关闭').click();
  w.resolveHistory();await pause(30);
  assert(w.comparisonRequests.length===1,'closing pending history cannot start an unwanted full comparison');
  $('#growthButton').click();w.resolveHistory();await pause(30);
  const compactButton=[...d.querySelectorAll('[data-growth-sheet] .sheet-foot button')].find(b=>b.textContent.includes('压缩旧历史'));
  assert(compactButton,'legacy optimization is offered only on demand');
  compactButton.click();await pause(30);
  assert(w.historyItems[1].id.endsWith('.roomyhist'),'manual optimization updates the history source');
  w.resolveHistory();await pause(30);
  assert(![...d.querySelectorAll('[data-growth-sheet] .sheet-foot button')].some(b=>b.textContent.includes('压缩旧历史')),'optimized records do not offer migration again');
  w.resolveComparison();await pause(30);
  [...d.querySelectorAll('[data-growth-sheet] .sheet-foot button')].find(b=>b.textContent==='关闭').click();
  $('#review').click();
  [...d.querySelectorAll('.sheet-foot button')].find(b=>b.textContent==='移到废纸篓').click();
  await pause(100);
  assert($('#cleanupResult').textContent.includes('仍占用磁盘'),'Trash is never advertised as freed space');
  assert($('#cleanupResult').textContent.includes('实测'),'fresh free-space measurement appears after cleanup');
  assert($('#candidateBytes').textContent==='0 B','successful cleanup removes candidates');
  assert(w.errors.length===0,'page errors: '+JSON.stringify(w.errors));
  frame.remove();
  return JSON.stringify({passed:true,manualHistoryOptimization:true,lightweightHistory:true,snapshotRevisionBinding:true,closedHistorySkipsComparison:true,explicitCheckboxes:true,reasonAndImpact:true,compactLayout:true,icons:true,cleanupTotals:true,selectionAcrossViews:true,trashIsNotFreedSpace:true,actualDiskSpace:true,cache:true,earlyEvents:true,partial:true,indeterminateAnimation:true,rescanPreservesMap:true,generationIsolation:true,cancellation:true});
} catch(error) {
  window.__scanFeedbackProbeFailure={error:String(error),pageErrors:frame.contentWindow.errors};
  throw error;
}
