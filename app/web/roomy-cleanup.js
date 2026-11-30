(function(root,factory){
  const api=factory(typeof module==='object'&&module.exports?require('./roomy-core.js'):root.RoomyCore);
  if(typeof module==='object'&&module.exports)module.exports=api;
  if(root)root.RoomyCleanup=api;
})(typeof window!=='undefined'?window:globalThis,function(core){
  'use strict';
  const contains=(parent,path)=>path===parent||path.startsWith(parent+'/');
  const normalized=path=>String(path||'').replace(/\/+$/,'');
  function cleanupView(layers,protectedPaths=[]){
    const protectedNormalized=protectedPaths.map(normalized);
    const candidates=(layers||[]).flatMap(layer=>(layer.children||[]).map(item=>({...item,
      path:normalized(item.path),category:layer.key||layer.id,categoryName:layer.name})))
      .filter(item=>item.path&&item.size>0&&['green','amber'].includes(item.risk)&&item.undo===true)
      .filter(item=>!protectedNormalized.some(path=>contains(path,item.path)||contains(item.path,path)))
      .sort((a,b)=>a.path.length-b.path.length||a.path.localeCompare(b.path));
    const items=[];
    for(const item of candidates){
      const parent=items.find(other=>contains(other.path,item.path));
      if(parent){
        // Never label a mixed parent as freely regenerable, or count its child twice.
        if(item.risk==='amber')parent.risk='amber';
        continue;
      }
      items.push({...item,children:[]});
    }
    items.sort((a,b)=>b.size-a.size);
    const groups=new Map();
    for(const item of items){
      if(!groups.has(item.category))groups.set(item.category,{id:'cleanup-'+item.category,key:item.category,
        name:item.categoryName,kind:'layer',size:0,children:[]});
      const group=groups.get(item.category);group.children.push(item);group.size+=item.size;
    }
    const eligible=items.filter(item=>item.selectable&&!item.cached);
    const bytes=items.reduce((sum,item)=>sum+item.size,0);
    return {items,eligible,bytes,pending:items.length-eligible.length,
      greenBytes:items.filter(item=>item.risk==='green').reduce((sum,item)=>sum+item.size,0),
      reviewBytes:items.filter(item=>item.risk==='amber').reduce((sum,item)=>sum+item.size,0),
      estimate:core.reclaimTotals(eligible),
      unknown:eligible.filter(item=>!item.reclaimEstimate||item.reclaimEstimate.kind==='none').length,
      root:{id:'cleanup-root',name:'清理候选',kind:'root',size:bytes,
        children:[...groups.values()].sort((a,b)=>b.size-a.size)}};
  }
  function spaceForecast(disk,view){
    if(!disk||!(disk.total>0)||!Number.isFinite(disk.free))return null;
    return {lower:Math.min(disk.total,disk.free+view.estimate.exact),
      upper:Math.min(disk.total,disk.free+view.estimate.exact+view.estimate.possibleAdditional),unknown:view.unknown};
  }
  function cleanupReason(item){
    const days=Number.isFinite(item.usedDays)?`最近使用记录：${item.usedDays} 天前`:
      Number.isFinite(item.mtimeDays)?`最近修改：${item.mtimeDays} 天前`:'';
    const impact={free:'缺失时由原应用重新生成，首次使用可能稍慢。',
      cheap:'下次使用可能需要重新生成或下载，请预留时间与网络。',
      costly:'重建或重新获取可能有较高成本，请先确认不再需要。'};
    return {rule:item.rule||'清理候选',why:item.evidence||'当前规则未提供充分依据，请先确认用途。',
      observation:days,impact:item.note||impact[item.rebuild]||'影响尚未明确，请查看项目用途后决定。',
      suggestion:item.gentle||'',recovery:item.undo===true?'先移入废纸篓，可在清空前恢复；清空后无法通过 Roomy 撤销。':'仅供查看，不提供清理操作。'};
  }
  return {cleanupView,spaceForecast,cleanupReason};
});
