(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
(function(){
 'use strict';
 const A=window.AutomationCore,$=id=>document.getElementById(id),esc=A.escape;
 const panel=$('automationPanel');if(!panel)return;
 const native=window.native?.available?window.native:null;
 const bytes=n=>window.CleanupCore.formatBytes(n||0);
 let data=null,editing=null,busy=false,type='time',pendingGlobal=null;
 const pendingToggles=new Map();
 const message=text=>{const node=$('automationMessage');if(node)node.textContent=text;};
 const formStatus=(text,kind)=>{const node=$('automationSaveStatus');if(!node)return;node.textContent=text;node.dataset.state=kind||'';node.hidden=!text;};
 const date=x=>x?new Date(x).toLocaleString():l10n('未设置');
 const button=(label,action,id)=>`<button class="ghost" data-auto-action="${action}" data-id="${esc(id)}">${label}</button>`;
 // 容量提醒按“有无时间条件 + 容量指标”识别：旧纯容量规则可能残留 scope，不能因此被当成定时规则。
 const isReminderRule=r=>!!r.metric&&!r.days;
 const isScanRule=r=>r.task==='scan';
 const isLegacy=r=>r.mode==='automatic'||r.metric==='usedPercent'||(!!r.metric&&!!r.days)||(!r.metric&&!!r.days&&!!r.scopes?.length&&r.task!=='scan');
 const switchControl=(checked,id,label,disabled)=>`<label class="auto-switch"><input type="checkbox" role="switch" data-auto-switch data-id="${esc(id)}" aria-label="${esc(label)}" aria-checked="${checked}"${checked?' checked':''}${disabled?' disabled':''}><span class="auto-switch-ui" aria-hidden="true"></span><span class="auto-switch-text">${checked?l10n('已启用'):l10n('已暂停')}</span></label>`;
 function setType(next,{reset=true}={}){
  type=next==='space'?'space':'time';
  panel.querySelectorAll('[data-auto-type]').forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.autoType===type)));
  const space=type==='space';
  $('autoDaysLabel').hidden=space;$('autoRepeatsLabel').hidden=space;
  $('autoSpaceRow').hidden=!space;
  $('autoTypeNote').textContent=space
   ?l10n('容量不足提醒只发送通知，不扫描缓存、不删除文件，也不需要选择范围。')
   :l10n('定时扫描会扫描可清理项目，不会删除文件；有新结果时通知你，结果需要你到清理页重新扫描并确认。');
  if(reset){
   $('autoName').value=space?l10n('容量不足提醒'):l10n('定时扫描');
   if(space){$('autoThreshold').value='20';$('autoRepeatsSpace').value='true';}
   else{$('autoDays').value='7';$('autoRepeats').value='true';}
  }
 }
 function reminderBlock(db){
  const runs=db.runs.filter(r=>r.reminderOnly===true);
  const last=runs[runs.length-1];
  $('automationReminder').innerHTML=last
   ?l10n`<strong>最近提醒</strong><p>${esc(date(last.updatedAt))} · ${esc(last.message)}</p><div class="management-tools"><button class="ghost" data-auto-action="openCleanup">查看空间并手动清理</button></div>`
   :l10n('<p>还没有容量提醒。创建“容量不足提醒”规则后，剩余空间低于阈值时这里会显示最近一次提醒。</p>');
 }
 function render(){
  window.RoomyLanguageUI?.render();
  if(!data)return;
  const db=data.database;
  const on=!db.paused&&data.service.state==='enabled';
  const shownOn=pendingGlobal===null?on:pendingGlobal;
  $('automationState').textContent=on?l10n('已开启'):db.paused?l10n('已暂停'):l10n('未启用');
  $('automationStateDetail').textContent=`${data.service.message} · ${db.paused?l10n('总开关已暂停'):l10n('规则检查已开启')}${data.volume?l10n(' · 本机用户磁盘当前剩余 ')+A.decimalGB(data.volume.available)+l10n(' / 共 ')+A.decimalGB(data.volume.total)+l10n('（十进制）'):l10n(' · 磁盘不可读取')}`;
  const enable=$('automationEnable');
  if(enable){
   enable.checked=shownOn;
   enable.setAttribute('aria-checked',String(shownOn));
   enable.disabled=busy||!native;
  }
  $('automationEnableText').textContent=shownOn?l10n('后台已开启'):l10n('后台关闭');
  reminderBlock(db);
  $('automationRules').innerHTML=db.rules.length?db.rules.map(r=>{
   const state=db.runtimes[r.id]||{},legacy=isLegacy(r),reminder=isReminderRule(r),scan=isScanRule(r);
   const disk=r.metric?`${r.metric==='usedPercent'?l10n('已用达到'):l10n('剩余低于')} ${r.threshold}${r.metric==='usedPercent'?'%':' GB'}`:'';
   const timing=scan?(r.repeats?l10n`每 ${r.days} 天扫描`:l10n`启用后 ${r.days} 天扫描一次`):reminder?disk:legacy?[r.days?l10n`每 ${r.days} 天`:'',disk].filter(Boolean).join(l10n(' 或 ')):(r.days?l10n`每 ${r.days} 天`:'');
   const repeat=reminder?(r.repeats?l10n('持续提醒'):l10n('只提醒一次')):'';
   const mode=legacy?l10n('旧规则需改为定时扫描'):reminder?l10n('只提醒，不会自动清理'):scan?l10n('只读扫描，不会删除文件'):r.mode==='automatic'?l10n('旧自动规则'):l10n('人工确认');
   const badge=legacy?l10n('<span class="auto-badge">旧规则需改为定时扫描</span>'):scan?l10n('<span class="auto-badge">只读</span>'):'';
   const next=scan?l10n`下次扫描：${esc(date(state.nextDue))}`:reminder?l10n('达到阈值时提醒；不扫描、不删除'):l10n`下次时间条件：${esc(date(state.nextDue))}`;
   const note=legacy?l10n('<p>旧规则不会自动删除文件，历史记录保留；请新建定时扫描规则。</p>')
    :reminder?l10n('<p>容量提醒只发送通知，不扫描也不删除。</p>')
    :l10n('<p>定时扫描会扫描可清理项目，不会删除文件；有新结果时通知你。</p>');
   const checked=pendingToggles.has(r.id)?pendingToggles.get(r.id):(r.enabled&&!state.blocker);
   const actions=legacy
    ?`${r.enabled?button(l10n('暂停旧规则'),'toggle',r.id):''} ${button(l10n('新建定时扫描'),'newRule',r.id)} ${button(l10n('删除规则'),'delete',r.id)}`
    :`${switchControl(checked,r.id,l10n('启用规则 ')+r.title,busy||!!state.blocker)} ${button(l10n('编辑'),'edit',r.id)} ${button(l10n('删除规则'),'delete',r.id)}`;
   return `<article class="auto-card"><strong>${esc(r.title)}</strong>${badge}<p>${esc([timing,repeat].filter(Boolean).join(' · ')||l10n('仅提醒'))} · ${mode} · ${r.enabled?l10n('已启用'):l10n('已暂停')}</p><p>${next}${state.blocker?' · '+esc(state.blocker):''}</p>${note}${actions}</article>`;
  }).join(''):l10n('<p>还没有定时扫描或容量提醒规则。</p>');
  const pending=db.runs.filter(r=>['scanning','awaitingConfirmation','running'].includes(r.status));
  $('automationPending').innerHTML=pending.length?pending.map(r=>`<article class="auto-card"><strong>${esc(r.title)}</strong><p>${esc(r.message||l10n('正在检查'))} · ${esc(date(r.updatedAt))}</p>${r.status==='awaitingConfirmation'?r.items.map(i=>`<label class="auto-item"><input type="checkbox" data-auto-item="${esc(r.id)}" value="${esc(i.id)}"><span>${esc(i.item.name)} · ${bytes(i.item.size)}<small>${esc(i.item.path)}</small><small>${esc(i.item.evidence)}</small></span></label>`).join('')+button(l10n('刷新清单'),'refresh',r.id)+' '+button(l10n('确认选中项移入废纸篓'),'approve',r.id):''} ${button(l10n('跳过本轮'),'skip',r.id)}</article>`).join(''):l10n('<p>没有等待处理的任务。</p>');
  $('automationHistory').innerHTML=db.runs.filter(r=>!pending.includes(r)).slice().reverse().slice(0,20).map(r=>{
   if(r.scanOnly===true||r.scanSummary){
    const s=r.scanSummary||{},summary=l10n`发现 ${Number(s.itemCount||0)} 项，可处理 ${Number(s.actionableCount||0)} 项，估算 ${bytes(s.estimatedBytes||0)}`;
    return l10n`<article class="auto-card"><strong>${esc(r.title)} · 定时扫描</strong><p>${esc(date(r.updatedAt))} · ${esc(r.message||summary)}</p><p>${esc(summary)}；没有删除任何文件。请到清理页重新扫描核验后自行选择。</p><div class="management-tools"><button class="ghost" data-auto-action="openCleanup">去清理页查看</button></div></article>`;
   }
   if(r.reminderOnly===true)return l10n`<article class="auto-card"><strong>${esc(r.title)} · 容量提醒</strong><p>${esc(date(r.updatedAt))} · ${esc(r.message)}</p><p>未扫描、未移入任何文件。</p></article>`;
   return l10n`<article class="auto-card"><strong>${esc(r.title)}</strong><p>${esc(date(r.updatedAt))} · ${esc(r.message)}</p><p>移入废纸篓 ${bytes(r.outcomes.filter(o=>o.ok).reduce((n,o)=>n+o.bytes,0))} · 可用空间实测增加 ${bytes(r.freedBytes)}</p>${r.outcomes.filter(o=>!o.ok).map(o=>`<p>${esc(o.message)}</p>`).join('')}${r.intentID&&!r.acknowledgedAt?button(l10n('已人工核对原目录与废纸篓'),'acknowledge',r.id):''}</article>`;
  }).join('')||l10n('<p>尚无执行或提醒记录。</p>');
 }
 function setBusy(value){
  busy=value;
  if(value)panel.setAttribute('aria-busy','true');else panel.removeAttribute('aria-busy');
  const save=$('automationSave');if(save)save.disabled=value;
  const enable=$('automationEnable');if(enable)enable.disabled=value||!native;
  panel.querySelectorAll('[data-auto-switch]').forEach(node=>{node.disabled=value;});
  if(!value)render();
 }
 async function action(fn,{onError}={}){
  if(busy)return false;
  setBusy(true);message('');
  try{await fn();return true;}
  catch(e){message(e.message||String(e));if(onError){try{await onError(e);}catch(_){}}return false;}
  finally{setBusy(false);}
 }
 async function refresh(){if(!native){$('automationState').textContent=l10n('需在应用内');return false;}data=await native.call('automationStatus');render();return true;}
 function reset(){editing=null;$('automationForm').reset();setType('time');$('automationSave').textContent=l10n('创建规则');formStatus('');}
 function openCleanup(){
  document.querySelector('[data-view="cleanup"]')?.click();
  requestAnimationFrame(()=>{document.getElementById('results')?.scrollIntoView({block:'start'})||window.scrollTo({top:0});});
 }
 function hideScanNotice(){const notice=$('automationScanNotice');if(notice)notice.hidden=true;}
 function openScan(){
  const nav=document.querySelector('[data-view="cleanup"]');
  if(!nav||typeof nav.click!=='function')return false;
  nav.click();
  const notice=$('automationScanNotice');
  if(notice)notice.hidden=false;
  return true;
 }
 function edit(id){
  const rule=data.database.rules.find(r=>r.id===id);if(!rule)return;
  if(isLegacy(rule)){message(l10n('旧规则需改为定时扫描；历史记录保留，请新建规则。'));return;}
  editing=id;setType(isReminderRule(rule)?'space':'time',{reset:false});
  $('autoName').value=rule.title;
  if(isReminderRule(rule)){
   // 容量提醒不需要范围：不读取缓存范围，也不保留旧记录里残留的 scope。
   $('autoThreshold').value=rule.threshold??20;$('autoRepeatsSpace').value=String(rule.repeats);
  }else{
   $('autoDays').value=rule.days??7;$('autoRepeats').value=String(rule.repeats);
  }
  $('automationSave').textContent=l10n('保存修改');formStatus('');$('automationForm').scrollIntoView({block:'start'});
 }
 $('automationForm').addEventListener('submit',event=>{
  event.preventDefault();
  if(busy)return;
  if(!native){formStatus(l10n('请在腾地儿应用中设置'),'error');return;}
  let payload;
  try{
   payload=A.rulePayload({id:editing,type,title:$('autoName').value,days:type==='space'?undefined:$('autoDays').value,
    repeats:type==='space'?$('autoRepeatsSpace').value==='true':$('autoRepeats').value==='true',
    threshold:type==='space'?$('autoThreshold').value:undefined,
    mode:'confirm',scopeIDs:[],metric:type==='space'?'availableGB':''});
  }catch(e){formStatus(e.message||String(e),'error');message(e.message||String(e));return;}
  const wasSpace=type==='space';
  formStatus(l10n('正在保存…'),'pending');
  action(async()=>{
   const saved=await native.call('automationSave',payload);
   reset();await refresh();
   const on=!!(data&&!data.database.paused&&data.service.state==='enabled');
   const due=saved&&saved.nextDue?date(saved.nextDue):l10n('未安排');
   const text=wasSpace
    ?l10n`已保存，容量低于阈值时只提醒。${on?l10n('后台已开启。'):l10n('后台尚未开启，请打开总开关。')}`
    :l10n`已保存，下次扫描 ${due}。${on?l10n('后台已开启。'):l10n('后台尚未开启，请打开总开关。')}`;
   formStatus(text,'ok');
  },{onError:async e=>{formStatus(e.message||String(e),'error');}});
 });
 panel.querySelectorAll('[data-auto-type]').forEach(b=>b.addEventListener('click',()=>{editing=null;setType(b.dataset.autoType);formStatus('');}));
 const enable=$('automationEnable');
 if(enable)enable.addEventListener('change',()=>{
  if(busy)return;
  const desired=!!enable.checked;
  pendingGlobal=desired;
  enable.setAttribute('aria-checked',String(desired));
  $('automationEnableText').textContent=desired?l10n('后台已开启'):l10n('后台关闭');
  action(async()=>{
   if(!native)throw Error(l10n('请在腾地儿应用中设置'));
   await native.call('automationBackground',{enabled:desired});
   await refresh();
  }).finally(()=>{pendingGlobal=null;render();});
 });
 panel.addEventListener('change',event=>{
  const input=event.target&&typeof event.target.closest==='function'?event.target.closest('[data-auto-switch]'):null;
  if(!input||busy)return;
  const id=input.dataset.id,desired=!!input.checked;
  pendingToggles.set(id,desired);
  action(async()=>{
   if(!native)throw Error(l10n('请在腾地儿应用中设置'));
   await native.call('automationToggle',{id,enabled:desired});
   await refresh();
  }).finally(()=>{pendingToggles.delete(id);render();});
 });
 $('automationRefresh').onclick=()=>action(refresh);
 $('automationCancelEdit').onclick=reset;
 $('automationSettings').onclick=()=>action(()=>native.call('automationBackground',{settings:true}));
 panel.addEventListener('click',event=>{const b=event.target.closest('[data-auto-action]');if(!b)return;const id=b.dataset.id,kind=b.dataset.autoAction;
  if(kind==='openCleanup'){openCleanup();return;}
  action(async()=>{
  if(kind==='edit'){edit(id);return;}
  if(kind==='newRule'){reset();$('automationForm').scrollIntoView({block:'start'});return;}
  if(kind==='toggle'){const r=data.database.rules.find(r=>r.id===id);await native.call('automationToggle',{id,enabled:!r.enabled||!!data.database.runtimes[id]?.blocker});}
  if(kind==='delete'){if(!window.confirm(l10n('删除这条规则？已有执行与恢复记录会保留。')))return;await native.call('automationDelete',{id});}
  if(kind==='refresh')await native.call('automationRefresh',{runID:id});
  if(kind==='acknowledge'){if(!window.confirm(l10n('已人工核对原目录、废纸篓与恢复记录？此操作只解除不确定状态，不会重试移动文件。')))return;await native.call('automationAcknowledge',{runID:id,confirmed:true});}
  if(kind==='skip')await native.call('automationSkip',{runID:id});
  if(kind==='approve'){
   const run=data.database.runs.find(r=>r.id===id),ids=Array.from(panel.querySelectorAll('[data-auto-item]:checked')).filter(e=>e.dataset.autoItem===id).map(e=>e.value);
   const payload=A.approval(run,ids);
   if(!window.confirm(l10n`将选中的 ${ids.length} 项移入废纸篓？执行前会再次检查；不会永久删除。`))return;
   await native.call('automationApprove',payload);
  }
  await refresh();
 });});
 $('automationScanRescan')?.addEventListener('click',()=>{hideScanNotice();$('homeRefresh')?.click();});
 $('automationScanDismiss')?.addEventListener('click',hideScanNotice);
 $('homeRefresh')?.addEventListener('click',hideScanNotice);
 window.RoomyAutomation={refresh:()=>action(refresh),openScan,get busy(){return busy;}};
 document.querySelector('[data-view="settings"]')?.addEventListener('click',()=>action(refresh));
 document.addEventListener('visibilitychange',()=>{if(!document.hidden&&!$('settingsView').hidden)action(refresh);});
})();

})();
