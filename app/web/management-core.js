(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
(function(root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.ManagementCore = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, () => {
  'use strict';
  function appResults(apps, {query='',filter='all',sort='size'}={}) {
    const tokens=String(query).toLocaleLowerCase().trim().split(/\s+/).filter(Boolean);
    return apps.filter(a=>tokens.every(t=>[a.title,a.bundleID,a.path].join(' ').toLocaleLowerCase().includes(t)) &&
      (filter==='running'?a.running:filter==='eligible'?!a.blockReason:filter==='system'?a.system:true))
      .sort(sort==='name'?(a,b)=>a.title.localeCompare(b.title,(globalThis.RoomyI18n?.locale || 'zh-CN'),{numeric:true}):(a,b)=>(b.size||0)-(a.size||0)||a.title.localeCompare(b.title,(globalThis.RoomyI18n?.locale || 'zh-CN'),{numeric:true}));
  }
  // 应用状态要在列表里直接看见，不能只藏在悬停提示里
  function appStatuses(a={}) {
    const out=[];
    if(a.running)out.push({key:'running',label:l10n('正在运行')});
    if(a.system)out.push({key:'system',label:l10n('系统应用')});
    if(a.blockReason&&!a.running)out.push({key:'blocked',label:l10n('不可卸载')});
    if(!out.length)out.push({key:'ready',label:l10n('可卸载')});
    return out;
  }
  function appStatusReason(a={}) {
    if(a.blockReason)return a.blockReason;
    if(a.running)return l10n('应用正在运行，退出后才能查看并卸载');
    if(a.system)return l10n('系统自带应用，不提供卸载');
    return '';
  }
  const UNINSTALL_GROUPS=[{key:'bundle',title:l10n('应用本体')},{key:'cache',title:l10n('可重建缓存')},
    {key:'diagnostic',title:l10n('诊断记录')},{key:'data',title:l10n('用户数据')},{key:'shared',title:l10n('共享与未确认')}];
  // 诊断记录单独成组：它有自己的原生可选择性，不能因为没单独归类就被当成“共享”只读
  function partGroup(part) {
    const role=part&&part.role;
    return role==='bundle'?'bundle':role==='cache'?'cache':role==='diagnostic'?'diagnostic':
      role==='data'?'data':'shared';
  }
  function uninstallGroups(parts, checked=new Set()) {
    return UNINSTALL_GROUPS.map(g=>{
      const items=(parts||[]).filter(p=>partGroup(p)===g.key);
      const chosen=items.filter(p=>p.entry&&p.entry.selectable&&!p.entry.userProtected&&checked.has(p.entry.id));
      return {...g,parts:items,count:items.length,bytes:items.reduce((s,p)=>s+(p.entry.size||0),0),
        selectedCount:chosen.length,selectedBytes:chosen.reduce((s,p)=>s+(p.entry.size||0),0)};
    });
  }
  // 只有应用本体和可重建缓存默认勾选；用户数据必须由用户逐项确认，共享与未确认只读。
  // 诊断记录即使原生标了 defaultChecked 也不进默认选择，用户自己勾才算数
  function defaultUninstallChecked(parts) {
    return (parts||[]).filter(p=>p.entry&&p.entry.selectable&&!p.entry.userProtected&&p.entry.defaultChecked&&
      ['bundle','cache'].includes(partGroup(p))).map(p=>p.entry.id);
  }
  // 只读的是归属不明的 review/shared；诊断记录按原生可选择性参与，不在这里被一刀切
  function uninstallSelection(parts, checked) {
    const chosen=parts.filter(p=>p.entry.selectable&&!p.entry.userProtected&&partGroup(p)!=='shared'&&checked.has(p.entry.id));
    return {ids:chosen.map(p=>p.entry.id),bytes:chosen.reduce((s,p)=>s+(p.entry.size||0),0),
      dataCount:chosen.filter(p=>partGroup(p)==='data').length,count:chosen.length};
  }
  function uninstallConfirm(title, s) {
    return l10n`将“${title}”的 ${s.count} 个已选项目移入废纸篓？\n`+
      (s.dataCount?l10n`其中 ${s.dataCount} 项是应用数据，可能包含文档、配置或登录状态。\n`:'')+
      l10n('共享及无法确认的组件会保留。清空废纸篓后才释放空间；可以在“记录与恢复”中还原文件。');
  }
  return {appResults,appStatuses,appStatusReason,uninstallGroups,defaultUninstallChecked,uninstallSelection,uninstallConfirm};
});

})();
