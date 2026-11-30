(function(root){
 'use strict';
 class CandidateList {
  constructor(element,{onToggle,onInspect,canCollect}){this.element=element;this.element.replaceChildren();this.onToggle=onToggle;this.onInspect=onInspect;this.canCollect=canCollect;this.rows=new Map();}
  render(items,selection,selectedPath){
   const keep=new Set(items.map(n=>n.path));
   for(const [path,row] of this.rows)if(!keep.has(path)){row.remove();this.rows.delete(path);}
   items.forEach((item,index)=>{
    let row=this.rows.get(item.path);
    if(!row){
     row=document.createElement('div');row.className='candidate-row';
     const check=document.createElement('input');check.type='checkbox';check.onchange=()=>this.onToggle(row.item);
     const detail=document.createElement('button');detail.type='button';detail.className='candidate-detail';detail.onclick=()=>this.onInspect(row.item);
     const mark=root.RoomyIcons.icon(item.category==='cache'?'cache':item.category==='models'?'model':item.category==='sess'?'log':'folder'),copy=document.createElement('span'),title=document.createElement('b'),reason=document.createElement('small'),size=document.createElement('span');size.className='candidate-size';
     copy.append(title,reason);detail.append(mark,copy,size);row.append(check,detail);
     Object.assign(row,{check,detail,mark,titleNode:title,reason,size});this.rows.set(item.path,row);
    }
    row.item=item;row.check.checked=selection.has(item.id);row.check.disabled=!this.canCollect(item);row.check.setAttribute('aria-label',`选择 ${item.name}`);
    const owner=['node_modules','.venv'].includes(item.name)?item.path.split('/').slice(-2,-1)[0]:'';
    row.titleNode.textContent=(item.rule||item.name)+(owner?' · '+owner:'');row.size.textContent=root.RoomyCore.formatBytes(item.size);
    const explanation=root.RoomyCleanup.cleanupReason(item);
    row.reason.textContent=item.cached?'等待验证':`${item.risk==='green'?'可再生':'需确认'} · ${explanation.why}`;
    row.detail.title=`${item.path}\n${explanation.why}`;row.detail.setAttribute('aria-label',`${item.name}，${row.reason.textContent}，查看清理依据`);
    row.classList.toggle('active',item.path===selectedPath);row.classList.toggle('needs-review',item.risk==='amber');
    if(this.element.children[index]!==row)this.element.insertBefore(row,this.element.children[index]||null);
   });
   this.element.classList.toggle('is-empty',items.length===0);
   this.element.setAttribute('data-empty','没有符合条件的候选');
  }
 }
 root.RoomyCandidateList=CandidateList;
})(window);
