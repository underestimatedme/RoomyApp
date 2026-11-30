(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
(function(root,factory){
  const api=factory(typeof module==='object'&&module.exports?require('./management-core.js'):root.ManagementCore,
    typeof module==='object'&&module.exports?require('./cleanup-core.js'):root.CleanupCore,
    typeof module==='object'&&module.exports?require('./roomy-core.js'):root.RoomyCore);
  if(typeof module==='object'&&module.exports)module.exports=api;
  if(root)root.ManagementUI=api;
})(typeof globalThis!=='undefined'?globalThis:this,(M,C,R)=>{
  'use strict';
  const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const bytes=C.formatBytes;
  function create({document,native=null,confirm,alert,notify=()=>{},isBusy=()=>false,onBusy=()=>{},onResult=()=>{}}){
    const $=id=>document.getElementById(id);
    const state={apps:[],warnings:[],appsLoaded:false,loadingApps:false,preview:null,previewRequest:0,loadingPreview:false,
      checked:new Set(),busy:false,query:'',filter:'all',sort:'size',appError:'',result:null,selectedAppId:''};
    const demoApps=[{id:'editor',title:'Pixel Editor',version:'2.4',bundleID:'com.demo.editor',path:'/Applications/Pixel Editor.app',size:420e6,running:false,system:false},
      {id:'notes',title:'Orbit Notes',version:'1.8',bundleID:'com.demo.notes',path:'/Applications/Orbit Notes.app',size:80e6,running:true,system:false,blockReason:l10n('应用正在运行，请先自行退出')},
      {id:'roomy',title:'Roomy',version:'0.1',bundleID:'com.atlaspaces.roomy',path:'/Applications/Roomy.app',size:4.3e6,system:false,running:true,blockReason:l10n('Roomy 自身不能在这里卸载')}];
    const spinner='<span class="page-spinner" aria-hidden="true"><svg class="ring" viewBox="0 0 48 48"><circle class="ring-track" cx="24" cy="24" r="20"/><circle class="ring-arc" cx="24" cy="24" r="20" stroke-dasharray="40 126"/></svg></span>';
    const emptyGlyph=label=>`<div class="page-empty" title="${esc(label)}" aria-label="${esc(label)}"><svg viewBox="0 0 24 24" aria-hidden="true"><rect x="4" y="4" width="16" height="16" rx="4" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M9 12h6" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg></div>`;
    // 图标只接受原生 applicationList 为已发现应用路径生成的小 PNG；其他内容一律退回首字
    const iconPattern=/^data:image\/png;base64,[A-Za-z0-9+/=]+$/;
    const hue=a=>{let h=0;for(const ch of String(a.bundleID||a.title))h=(h*31+ch.charCodeAt(0))%360;return h;};
    const appIcon=a=>{const src=String(a.icon||'');
      return iconPattern.test(src)&&src.length<=200000
        ? `<img class="app-icon" src="${esc(src)}" alt="" width="40" height="40">`
        : `<span class="app-icon app-icon-fallback" style="--h:hsl(${hue(a)} 60% 50%)" aria-hidden="true">${esc((Array.from(String(a.title||'').trim())[0]||'?').toUpperCase())}</span>`;};
    const appRow=a=>{
      const selected=state.selectedAppId===a.id,reason=M.appStatusReason(a);
      const disabled=state.busy||state.loadingApps||isBusy();
      return `<button type="button" class="app-row${selected?' selected':''}${a.blockReason?' blocked':''}" data-app-preview="${esc(a.id)}" aria-current="${selected?'true':'false'}" title="${esc([a.title,a.bundleID,a.path].filter(Boolean).join('\n'))}" ${disabled?'disabled':''}>`+
        appIcon(a)+
        `<span class="app-main"><span class="app-name">${esc(a.title)}</span>${a.version?l10n`<span class="app-meta">版本 ${esc(a.version)}</span>`:''}${reason?`<span class="app-status-note">${esc(reason)}</span>`:''}</span>`+
        `<span class="app-statuses">${M.appStatuses(a).map(s=>`<span class="app-status ${s.key}">${esc(s.label)}</span>`).join('')}</span>`+
        l10n`<span class="app-size"><b>${bytes(a.size)}</b><small>本体</small></span>`+
        l10n`<span class="app-action">查看卸载内容</span></button>`;
    };
    const appEmpty=()=>state.loadingApps?l10n`<div class="page-empty app-loading">${spinner}<p>读取应用与本体大小，关联数据点选后统计</p></div>`
      :state.appError?l10n`<div class="page-empty app-error"><p>读取应用失败</p><p class="warn-text">${esc(state.appError)}</p><p>点右上角刷新重试。</p></div>`
      :state.apps.length?emptyGlyph(l10n('没有符合搜索或筛选的应用')):emptyGlyph(l10n('没有找到应用'));
    const roleWord=(part,e)=>e.userProtected?l10n('已保护'):part.role==='bundle'?l10n('应用本体'):part.role==='cache'?(e.defaultChecked?l10n('可重建'):l10n('需确认缓存')):part.role==='diagnostic'?l10n('诊断记录'):part.role==='data'?l10n('需确认用户数据'):l10n('仅查看');
    // 预览在列表上方：只有最新一次预览落地后才把视口带过去、把焦点放到详情标题上
    const focusPreview=()=>{
      const box=$('appPreview'),title=$('previewTitle');
      if(box&&typeof box.scrollIntoView==='function')box.scrollIntoView({block:'nearest'});
      if(title&&typeof title.focus==='function')title.focus({preventScroll:true});
    };
    // 关闭预览后焦点回到刚才那一行，视口不动；找不到那一行就保持列表原位置
    const focusAppRow=id=>{
      if(!id||typeof document.querySelectorAll!=='function')return false;
      const row=Array.from(document.querySelectorAll('[data-app-preview]')||[]).find(n=>n&&n.dataset&&n.dataset.appPreview===id);
      if(!row||typeof row.focus!=='function')return false;
      row.focus({preventScroll:true});return true;
    };
    function renderApps(){
      globalThis.RoomyLanguageUI?.render();
      const apps=M.appResults(state.apps,state);
      // 顶部只留一个数量；读取中的提示是列表区的转圈和可见说明
      $('appSummary').textContent=state.loadingApps?'':!native?l10n('演示'):apps.length===state.apps.length?String(apps.length):`${apps.length} / ${state.apps.length}`;
      $('appSummary').title=state.loadingApps?'':l10n('当前结果 / 全部应用')+(!native?l10n(' · 演示样本，只影响本页数据'):'');
      $('appWarnings').textContent=state.appError||state.warnings.join(' · ');
      $('appWarnings').hidden=!$('appWarnings').textContent;
      $('appLoadNote').textContent=state.loadingApps?l10n('读取应用与本体大小，关联数据点选后统计')
        :state.apps.length?l10n('列表大小为应用本体，不含关联数据；点开应用后统计关联内容。'):'';
      $('appLoadNote').hidden=!$('appLoadNote').textContent;
      $('refreshApps').disabled=state.loadingApps||state.busy||isBusy();
      $('appRows').innerHTML=apps.length?apps.map(appRow).join(''):appEmpty();
      const p=state.preview;
      $('appPreview').hidden=!p&&!state.loadingPreview;
      $('previewTitle').innerHTML=state.loadingPreview?spinner:p?esc(p.app.title):'';
      $('previewTitle').title=p?l10n`${p.app.title} · 卸载预览`:'';
      const groups=p?M.uninstallGroups(p.parts,state.checked):[];
      const bundle=groups.find(g=>g.key==='bundle');
      $('previewMeta').hidden=!p;
      $('previewMeta').textContent=p?[l10n`本体 ${bytes(bundle?bundle.bytes:p.app.size||0)}`,p.app.version?l10n`版本 ${p.app.version}`:'',
        p.app.running?l10n('正在运行，不能卸载'):''].filter(Boolean).join(' · '):'';
      const notices=p?p.notices||[]:[];
      const incomplete=notices.some(n=>/跳过|未能完整|未完整|不完整|无法读取|无法检查|不可安全读取|未读取|incomplete|cannot|could not|skipped|unreadable|not fully|unverified/i.test(n));
      $('previewNotices').hidden=!notices.length;
      $('previewNotices').innerHTML=notices.length?l10n`<summary class="warn-text">提示 ${notices.length}</summary>${notices.map(n=>`<p>${esc(n)}</p>`).join('')}`:'';
      $('previewScanNote').hidden=!incomplete;
      $('previewScanNote').textContent=incomplete?l10n('关联数据可能未完整扫描；未列出的内容不会被处理。'):'';
      $('previewParts').innerHTML=p?groups.map(g=>{
        const head=l10n`<div class="uninstall-group-head"><strong>${esc(g.title)}</strong><span>${g.count} 项 · ${bytes(g.bytes)}${g.selectedCount?l10n` · 已选 ${g.selectedCount} 项 ${bytes(g.selectedBytes)}`:''}${g.key==='shared'&&g.count?l10n(' · 只读保留'):''}</span></div>`;
        const rows=g.parts.map(part=>{
          const e=part.entry,shared=g.key==='shared';
          const disabled=shared||!e.selectable||e.userProtected||state.busy||isBusy()||state.loadingApps;
          const checked=!shared&&state.checked.has(e.id)&&e.selectable&&!e.userProtected;
          const label=shared?(part.role==='review'?l10n('共享保留'):l10n('未确认保留')):roleWord(part,e)+((g.key==='data'||g.key==='diagnostic')&&!e.userProtected?l10n(' · 默认不选'):'');
          return l10n`<div class="uninstall-part" title="${esc([e.evidence,e.path].filter(Boolean).join('\n'))}"><input id="uninstall-${esc(e.id)}" aria-label="选择 ${esc(e.title)}" type="checkbox" data-uninstall-part="${esc(e.id)}" ${checked?'checked':''} ${disabled?'disabled':''}><div><label for="uninstall-${esc(e.id)}"><strong>${esc(e.title)}</strong></label><span class="risk-pill${shared?' review':''}">${esc(label)}</span><p class="path">${esc(e.path)}</p><button class="link" data-management-reveal="${esc(e.path)}">在 Finder 中显示</button>${!shared&&e.selectable&&!e.userProtected?l10n` <button class="link" data-app-protect="${esc(e.id)}" ${disabled?'disabled':''}>保护此项</button>`:''}</div><span>${bytes(e.size)}</span></div>`;
        }).join('');
        return `<section class="uninstall-group" data-uninstall-group="${g.key}">${head}${rows||l10n`<p class="uninstall-group-empty">未发现相关项目。</p>`}</section>`;
      }).join(''):'';
      const s=M.uninstallSelection(p?.parts||[],state.checked);
      $('uninstallSummary').textContent=p?l10n`已选 ${s.count} 项 · ${bytes(s.bytes)} 可移入废纸篓${s.dataCount?l10n` · 含用户数据 ${s.dataCount} 项`:''}`:'';
      $('uninstallSummary').title=p?groups.map(g=>l10n`${g.title} ${g.count} 项 · ${bytes(g.bytes)}`).join('\n'):'';
      const shared=groups.find(g=>g.key==='shared');
      $('uninstallNote').textContent=p?l10n`共享与未确认 ${shared?shared.count:0} 项只读保留，不计入总计；移入废纸篓后在清空之前仍可在“记录与恢复”中还原。`:'';
      $('uninstallNote').hidden=!p;
      $('uninstallRun').disabled=!p||!s.count||state.busy||isBusy()||state.loadingPreview||state.loadingApps;
      $('uninstallRun').textContent=state.busy?l10n('正在处理…'):p?l10n`移入废纸篓 ${bytes(s.bytes)}`:l10n('请选择项目');
      $('previewClose').disabled=state.busy||isBusy()||state.loadingApps;
      $('appResult').hidden=!state.result;
      if(state.result){const failed=state.result.outcomes.filter(o=>!o.ok);$('appResult').innerHTML=l10n`<strong title="可在“记录与恢复”中找回">${esc(C.resultText(state.result))}</strong><p>${state.result.outcomes.filter(o=>o.ok).length} 项完成${failed.length?l10n` · ${failed.length} 项未完成`:''}</p>${failed.map(o=>`<p class="warn-text">${esc(o.message)}</p>`).join('')}`;}
    }
    function render(){renderApps();}
    async function loadApps(){
      if(state.busy||isBusy()||state.loadingApps)return;
      state.loadingApps=true;state.appError='';state.previewRequest++;state.preview=null;state.loadingPreview=false;state.selectedAppId='';renderApps();
      try{const r=native?await native.call('applicationList'):{apps:demoApps,warnings:[]};state.apps=r.apps||[];state.warnings=r.warnings||[];state.appsLoaded=true;}
      catch(e){state.appError=e.message;}finally{state.loadingApps=false;renderApps();}
    }
    function demoPreview(id){
      const app=state.apps.find(a=>a.id===id)||demoApps[0];
      const make=(key,title,path,size,role)=>({role,entry:{id:key,title,path,size,evidence:role==='data'?l10n('可能包含文档、配置或登录状态，请逐项确认'):role==='review'?l10n('归属不确定，只能查看'):l10n('按精确应用标识匹配'),selectable:!app.blockReason&&role!=='review',defaultChecked:!app.blockReason&&['bundle','cache'].includes(role)}});
      return {token:'demo-'+id,app,notices:[l10n('演示样本，只影响本页数据。'),l10n('共享内容只供查看，用户数据需要单独勾选。')],parts:[make(id+'-app',l10n('应用本体'),app.path,app.size,'bundle'),make(id+'-cache',l10n('可重建缓存'),'/Users/demo/Library/Caches/'+app.bundleID,1.2e9,'cache'),make(id+'-data',l10n('应用数据 · Application Support'),'/Users/demo/Library/Application Support/'+app.bundleID,240e6,'data'),make(id+'-group',l10n('共享内容 · 同厂商应用'),'/Users/demo/Library/Group Containers/group.demo',360e6,'review')]};
    }
    async function previewApp(id){
      if(state.busy||isBusy()||state.loadingApps)return;
      const ticket=++state.previewRequest;state.loadingPreview=true;state.preview=null;state.appError='';renderApps();
      let landed=false;
      try{const p=native?await native.call('applicationPreview',{id}):demoPreview(id);
        if(ticket!==state.previewRequest)return;state.preview=p;state.selectedAppId=id;
        state.checked=new Set(M.defaultUninstallChecked(p.parts));landed=true;}
      catch(e){if(ticket===state.previewRequest)state.appError=e.message;}
      // 只有当前这一张 ticket 落地才动视口和焦点，旧响应回来时既不改预览也不抢焦点
      finally{if(ticket===state.previewRequest){state.loadingPreview=false;renderApps();if(landed)focusPreview();}}
    }
    async function runUninstall(){
      const p=state.preview;if(!p||state.busy||isBusy()||state.loadingPreview||state.loadingApps)return;
      const s=M.uninstallSelection(p.parts,state.checked);if(!s.count||!confirm(M.uninstallConfirm(p.app.title,s)))return;
      state.busy=true;onBusy(true);renderApps();
      let success=false;
      try{const r=native?await native.call('applicationUninstall',{token:p.token,ids:s.ids}):{outcomes:s.ids.map(id=>({id,ok:true})),freed:0,trashed:s.bytes};
        state.result=r;state.preview=null;state.previewRequest++;state.checked.clear();onResult(r);notify(l10n('处理完成，请查看逐项结果；移入废纸篓的内容尚未释放空间。'));success=true;
      }catch(e){alert(e.message);}finally{state.busy=false;onBusy(false);renderApps();}
      if(success)await loadApps();
    }
    async function protectPreview(id){
      const p=state.preview;if(!p||state.busy||isBusy())return;
      state.busy=true;onBusy(true);renderApps();
      try{if(native)state.preview=await native.call('applicationProtect',{token:p.token,id});else{const e=p.parts.find(x=>x.entry.id===id)?.entry;if(e){e.userProtected=true;e.selectable=false;}}
        state.checked=new Set(state.preview.parts.filter(x=>x.entry.selectable&&!x.entry.userProtected&&state.checked.has(x.entry.id)).map(x=>x.entry.id));notify(l10n('已保护此项，可在保护清单中管理。'));}
      catch(e){alert(e.message);}finally{state.busy=false;onBusy(false);renderApps();}
    }
    async function open(view){
      if(view==='apps'&&!state.appsLoaded&&!state.loadingApps)await loadApps();
    }
    $('appSearch').addEventListener('input',e=>{state.query=e.target.value;renderApps();});
    $('appFilter').addEventListener('change',e=>{state.filter=e.target.value;renderApps();});
    $('appSort').addEventListener('change',e=>{state.sort=e.target.value;renderApps();});
    $('refreshApps').addEventListener('click',loadApps);
    $('previewClose').addEventListener('click',()=>{if(state.busy||isBusy())return;
      const back=state.selectedAppId;
      state.previewRequest++;state.preview=null;state.loadingPreview=false;state.selectedAppId='';renderApps();
      focusAppRow(back);});
    $('uninstallRun').addEventListener('click',runUninstall);
    document.addEventListener('change',e=>{const id=e.target.dataset?.uninstallPart;if(!id||state.busy||isBusy())return;const part=state.preview?.parts.find(p=>p.entry.id===id);if(!part?.entry.selectable||part.entry.userProtected)return;e.target.checked?state.checked.add(id):state.checked.delete(id);renderApps();});
    document.addEventListener('click',e=>{
      const app=e.target.closest('[data-app-preview]');if(app){previewApp(app.dataset.appPreview);return;}
      const protect=e.target.closest('[data-app-protect]');if(protect){protectPreview(protect.dataset.appProtect);return;}
      const reveal=e.target.closest('[data-management-reveal]');if(reveal&&native)native.call('reveal',{path:reveal.dataset.managementReveal}).catch(e=>alert(e.message));
    });
    return {state,render,open,loadApps,previewApp,runUninstall,protectPreview,get busy(){return state.busy||state.loadingApps||state.loadingPreview;}};
  }
  return {create};
});

})();
