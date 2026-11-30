(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;if(root)root.AutomationCore=api;})(typeof globalThis==='undefined'?this:globalThis,()=>{
 'use strict';
 const escape=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 const GB=1e9;
 // Decimal GB, the same unit the native policy compares against (available / 1e9).
 function decimalGB(value){const n=Number(value);if(!Number.isFinite(n)||n<0)return l10n('未知');return (n/GB).toFixed(1)+' GB';}
 function ruleType(form){
  if(form&&form.type)return form.type==='space'?'space':'time';
  return form&&form.metric==='availableGB'?'space':'time';
 }
 function rulePayload(form){
  form=form||{};
  if(form.metric==='usedPercent')throw Error(l10n('新规则不再提供“已用百分比”条件，请改用“剩余低于 N GB”'));
  const title=String(form.title||'').trim();
  if(!title||title.length>120)throw Error(l10n('请填写 1–120 字的规则名称'));
  const hasDays=form.days!=null&&form.days!=='',hasMetric=form.metric!=null&&form.metric!=='';
  // A hidden field must never smuggle a second trigger through: the two rule kinds are exclusive.
  if(hasDays&&hasMetric)throw Error(l10n('规则不能同时包含定时条件和容量条件'));
  if(form.type==='space'&&(hasDays||form.task))throw Error(l10n('容量提醒不能包含定时条件或扫描任务'));
  const type=ruleType(form),id=form.id||undefined;
  // New rules never bind a cleanup scope: both kinds are read-only or notification-only.
  const scopeIDs=[...new Set(form.scopeIDs||[])];
  if(scopeIDs.length)throw Error(type==='space'?l10n('容量提醒不需要选择缓存范围'):l10n('定时扫描不需要选择缓存范围'));
  if(form.mode&&form.mode!=='confirm')throw Error(type==='space'?l10n('容量不足只做提醒，不会自动清理'):l10n('定时扫描只生成结果，不会自动清理'));
  if(type==='space'){
   const threshold=Number(form.threshold);
   if(!Number.isFinite(threshold)||threshold<=0)throw Error(l10n('请填写剩余空间提醒阈值（GB），例如 20'));
   const payload={title,repeats:!!form.repeats,metric:'availableGB',threshold,mode:'confirm',scopeIDs:[]};
   if(id)payload.id=id;
   return payload;
  }
  if(form.task&&form.task!=='scan')throw Error(l10n('未知的自动化任务类型'));
  if(form.metric&&form.metric!=='')throw Error(l10n('定时扫描不能包含容量条件'));
  const days=Number(form.days);
  if(form.days==null||form.days===''||!Number.isInteger(days)||days<1||days>3650)throw Error(l10n('天数应为 1–3650 的整数'));
  const payload={title,task:'scan',days,repeats:!!form.repeats,mode:'confirm',scopeIDs:[],metric:''};
  if(id)payload.id=id;
  return payload;
 }
 function approval(run,ids,now=Date.now()){
  if(!run||run.scanOnly===true||run.reminderOnly===true)throw Error(l10n('定时扫描或容量提醒记录不能确认清理'));
  const age=now-Date.parse(run.updatedAt), selected=[...new Set(ids)];
  if(run.status!=='awaitingConfirmation'||!Number.isFinite(age)||age<0||age>86400000)throw Error(l10n('清单已失效，请刷新后重新确认'));
  if(!selected.length||selected.some(id=>!run.items.some(item=>item.id===id)))throw Error(l10n('请选择当前清单中的项目'));
  return {runID:run.id,token:run.token,ids:selected,confirmed:true};
 }
 return {escape,rulePayload,approval,decimalGB};
});

})();
