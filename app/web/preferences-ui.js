(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;if(root)root.PreferencesUI=api;})(typeof globalThis!=='undefined'?globalThis:this,()=>{
  'use strict';
  const esc=value=>String(value??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));

  function applyAdvice(entries,payload){
    const hints=new Map((payload.entries||[]).map(e=>[e.id,e.preference]));
    return entries.map(e=>({...e,preference:payload.available===true&&payload.enabled===true?hints.get(e.id)||null:null}));
  }

  const TIER_TITLES={obsolete:l10n('放心清'),rebuildable:l10n('可选清'),review:l10n('确认后清'),locked:l10n('不能删')};
  const tierTitle=(tier,title)=>title||TIER_TITLES[tier]||String(tier??'');
  const formatDate=value=>{const time=new Date(value);return Number.isNaN(time.getTime())?'':time.toLocaleString((globalThis.RoomyI18n?.locale || 'zh-CN'));};

  function create({document,native=null,isBusy=()=>false,onChange=()=>{},confirm=()=>false}){
    const $=id=>document.getElementById(id);
    let working=false,state={available:false,rows:[],entries:[]},tiers={overrides:[],history:[]},loaded=false;
    function render(){
      globalThis.RoomyLanguageUI?.render();
      $('preferencesEnabled').checked=state.available===true&&state.enabled===true;
      $('preferencesEnabled').disabled=working||isBusy()||!native||!state.available;
      $('preferencesRefresh').disabled=working||isBusy()||!native;
      $('preferencesReset').disabled=working||isBusy()||!native;
      // 首屏只放一个短状态词（可带调整数）；"从新的人工操作开始学习、数据仅在本机"等说明在详情里
      const adjusted=(tiers.overrides||[]).length;
      $('preferencesStatus').textContent=working?l10n('读取中…'):state.warning||(!native?l10n('需在应用内'):state.enabled?l10n`已开启${adjusted?l10n` · ${adjusted} 项调整`:''}`:l10n('已关闭'));
      $('preferencesStatus').title=state.warning||'';
      $('preferencesRows').innerHTML=(state.rows||[]).length?state.rows.map(row=>{
        const time=new Date(row.lastAt);const date=Number.isNaN(time.getTime())?'':time.toLocaleString((globalThis.RoomyI18n?.locale || 'zh-CN'));
        return l10n`<div class="record-row"><div class="record-head"><strong>${esc(row.title)}</strong><span>${Number(row.cleanupDays)||0} 个清理日期</span></div><p>${esc(row.reason)}</p>${row.owner?`<p>${esc(row.owner)} · ${esc(row.kind)}</p>`:''}${row.path?`<p class="path">${esc(row.path)}</p>`:''}<p>${esc(date)}</p></div>`;
      }).join(''):l10n('<p class="empty-state">还没有学习记录。腾地儿内成功的人工清理会在这里积累。</p>');
      renderTiers();
    }
    function renderTiers(){
      const locked=working||isBusy()||!native;
      const overrides=tiers.overrides||[],history=tiers.history||[];
      // A store that could not be read is not the same as having no adjustments.
      const unavailable=loaded&&state.available===false;
      $('tierRows').innerHTML=unavailable?l10n('<p class="empty-state">档位调整记录暂时无法读取，请稍后刷新；已有的调整不会丢失。</p>'):overrides.length?overrides.map(o=>{
        const origin=o.originText||(o.origin==='manual'?l10n('你调整过'):l10n('腾地儿按你的习惯调整'));
        const basis=o.reason&&o.reason!==origin?l10n` · 依据：${esc(o.reason)}`:'';
        return l10n`<div class="record-row"><div class="record-head"><strong>${esc(o.label||l10n('未命名类别'))}</strong><span>${esc(tierTitle(o.fromTier,o.fromTierTitle))} → ${esc(tierTitle(o.tier,o.tierTitle))}</span></div><p>${esc(origin)}${basis}</p><p>${esc(formatDate(o.at))}</p><div class="record-actions"><button class="ghost" data-action="undoTier" data-id="${esc(o.keyID)}"${locked?' disabled':''}>撤销</button></div></div>`;
      }).join(''):l10n('<p class="empty-state">还没有档位调整。在清理页把项目换档，或让腾地儿按你的习惯调整后，会在这里列出。</p>');
      $('tierHistory').innerHTML=history.length?history.slice(-30).reverse().map(o=>
        `<div class="record-row"><div class="record-head"><strong>${esc(o.label||l10n('未命名类别'))}</strong><span>${esc(tierTitle(o.fromTier,o.fromTierTitle))} → ${esc(tierTitle(o.tier,o.tierTitle))}</span></div><p>${esc(o.originText||'')}${o.reason?' · '+esc(o.reason):''}</p><p>${esc(formatDate(o.at))}</p></div>`
      ).join(''):unavailable?'':l10n('<p class="empty-state">暂无调整历史。</p>');
      $('tierReset').disabled=locked||unavailable||!overrides.some(o=>o.origin==='manual');
    }
    async function refresh(args={}){
      if(working||isBusy()||!native)return;
      working=true;render();
      try{state=await native.call('cleanupPreferences',args);tiers=state.tierOverrides||{overrides:[],history:[]};onChange(state);}
      catch(error){state={available:false,rows:[],entries:[],warning:error.message};tiers={overrides:[],history:[]};onChange(state);}
      finally{loaded=true;working=false;render();}
    }
    $('preferencesEnabled').addEventListener('change',()=>refresh({enabled:$('preferencesEnabled').checked}));
    $('preferencesRefresh').addEventListener('click',()=>refresh());
    $('preferencesReset').addEventListener('click',()=>{
      if(working||isBusy()||!native||!confirm(l10n('清空所有学习记录？开关状态、保护清单、清理历史和恢复记录都会保留。')))return;
      return refresh({reset:true});
    });
    async function changeTiers(method,args){
      if(working||isBusy()||!native)return;
      working=true;render();
      try{
        const result=await native.call(method,args);
        tiers={overrides:result.overrides||[],history:result.history||[]};
        onChange({...state,entries:state.entries,tierEntries:result.entries||null,warnings:result.warnings||[]});
      }catch(error){state={...state,warning:error.message};}
      finally{working=false;render();}
    }
    $('tierRows').addEventListener('click',event=>{
      const button=event.target?.closest?.('button[data-action]');
      if(!button||button.dataset.action!=='undoTier'||!button.dataset.id)return;
      return changeTiers('cleanupTierUndo',{keyID:button.dataset.id});
    });
    $('tierReset').addEventListener('click',()=>{
      if(working||isBusy()||!native||!confirm(l10n('重置全部手动调整？腾地儿按习惯做的调整会保留，历史记录也会保留。')))return;
      return changeTiers('cleanupTierResetManual',{});
    });
    render();
    return {open:()=>refresh(),refresh,get busy(){return working;}};
  }
  return {create,applyAdvice};
});

})();
