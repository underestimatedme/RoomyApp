(function(root,factory){
  const api=factory();
  if(typeof module==='object'&&module.exports)module.exports=api;
  if(root)root.RoomyScanActivity=api;
})(typeof window!=='undefined'?window:globalThis,function(){
  'use strict';
  class ScanActivity {
    constructor(){this.status='idle';}
    start(generation,now){
      this.generation=generation;this.status='running';this.phase='preparing';
      this.startedAt=now;this.updatedAt=now;this.finishedAt=null;
      this.files=0;this.directories=0;this.path='';this.cached=false;this.message='';
    }
    receive(type,event,now){
      if(this.status!=='running'||!Number.isFinite(this.generation)||event.generation!==this.generation)return;
      this.updatedAt=now;
      if(type==='progress'){
        this.files=Math.max(this.files,Number(event.files)||0);
        this.directories=Math.max(this.directories,Number(event.directories)||0);
        if(event.path)this.path=event.path;
        this.phase=event.phase==='reconciling'?'reconciling':'scanning';
      }else if(type==='validation'){
        if(event.trust==='validating')this.phase='validating';
        else if(event.trust==='fresh')this.phase='reconciling';
        else this.phase='scanning';
      }else if(type==='snapshot'){
        if(event.cached){this.cached=true;this.phase='validating';}
        else if(event.complete!==true)this.phase='scanning';
        if(event.complete===true){this.status='complete';this.finishedAt=now;this.path='';}
      }else if(type==='cancelled'||type==='failed'){
        this.status=type;this.finishedAt=now;this.path='';this.message=event.message||'';
      }
    }
    finish(status,now,message=''){if(this.status!=='running')return;this.status=status;this.finishedAt=now;this.message=message;this.path='';}
    view(now){
      const busy=this.status==='running';
      const seconds=Math.max(0,((this.finishedAt??now)-(this.startedAt??now))/1000);
      const elapsed=seconds<10?`${seconds.toFixed(1)} 秒`:seconds<60?`${Math.floor(seconds)} 秒`:`${Math.floor(seconds/60)} 分 ${Math.floor(seconds%60)} 秒`;
      const titles={preparing:'正在开始扫描',validating:'正在检查磁盘变化',scanning:'正在扫描文件',reconciling:'正在整理扫描结果'};
      const title=busy?titles[this.phase]:this.status==='complete'?(this.cached&&!this.files&&!this.directories?'检查完成':'扫描完成'):this.status==='cancelled'?'扫描已停止':this.status==='failed'?'扫描失败':'';
      // The backend has no total until traversal finishes. Counts may restart for
      // each incremental subtree, so their maximum is an honest lower bound only.
      const counts=this.files||this.directories?`已读取至少 ${this.files.toLocaleString('en-US')} 个文件、${this.directories.toLocaleString('en-US')} 个目录`:'';
      let detail=busy?(counts||(this.phase==='validating'?'显示上次结果，正在检查是否需要更新':'总量尚未知，结果会陆续显示')):this.status==='complete'?'扫描结果已更新':this.status==='cancelled'?'保留已读取的内容，结果不完整':this.message;
      if(busy&&now-this.updatedAt>10000)detail=`等待系统读取返回 · ${counts||'当前结果尚不完整'}`;
      return {visible:this.status!=='idle',busy,title,detail,path:busy?this.path:'',elapsed,percent:null};
    }
  }
  return {ScanActivity};
});
