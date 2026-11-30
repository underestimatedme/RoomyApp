(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;else root.AuthorUI=api;})(typeof globalThis!=='undefined'?globalThis:this,()=>{
 'use strict';
 const validURL=value=>{try{const u=new URL(value);return u.protocol==='https:'&&!u.username&&!u.password&&!/[\x00-\x20\x7f]/.test(value);}catch(_){return false;}};
 function create({document,window,i18n,native,isBusy=()=>false,modalChanged=()=>{},startupDelayMs=30000}){
  const $=id=>document.getElementById(id),text=(zh,en)=>i18n?.language==='en'?en:zh;
  const localized=value=>String(i18n?.language==='en'?value?.en||value?.zh||'':value?.zh||value?.en||'');
  let model={enabled:true,popups:true,products:[],announcements:[]},working=false,open=false,pending=false,opener=null,destroyed=false;
  const attempted=new Set();
  const readyAt=Date.now()+startupDelayMs;
  function render(){
   if(!$('authorEnabled'))return;
   $('authorEnabled').checked=model.enabled;$('authorEnabled').setAttribute('aria-checked',String(model.enabled));
   $('authorEnabled').disabled=working||!native;
   $('authorPopups').checked=model.popups;$('authorPopups').setAttribute('aria-checked',String(model.popups));
   $('authorPopups').disabled=working||!native||!model.enabled;
   const list=$('authorProducts');list.replaceChildren();
   if(model.enabled)for(const item of model.products||[]){
    if(!validURL(item.url))continue;
    const card=document.createElement('article'),title=document.createElement('strong'),body=document.createElement('p'),link=document.createElement('a');
    card.className='author-product';title.textContent=localized(item.title);body.textContent=localized(item.body);
    link.href=item.url;link.rel='noreferrer noopener';link.textContent=text('了解更多','Learn More')+' · '+new URL(item.url).hostname;
    card.append(title,body,link);list.append(card);
   }
   list.hidden=!list.children.length;
   window?.RoomyLanguageUI?.render();
  }
  function close(){
   if(!open)return;open=false;$('authorAnnouncement').hidden=true;modalChanged();
   const target=opener?.isConnected&&!opener.disabled?opener:document.querySelector('.workspace-nav [aria-selected=true]');
   target?.focus?.({preventScroll:true});
  }
  function paintPopup(item){
   opener=document.activeElement;open=true;
   $('authorPopupTitle').textContent=localized(item.title);$('authorPopupBody').textContent=localized(item.body);
   $('authorPopupClose').textContent=text('关闭','Close');$('authorPopupSkip').textContent=text('暂不查看','Not Now');
   const link=$('authorPopupLink');link.hidden=!item.url||!validURL(item.url);
   if(!link.hidden){link.href=item.url;link.rel='noreferrer noopener';link.textContent=(localized(item.buttonTitle)||text('了解更多','Learn More'))+' · '+new URL(item.url).hostname;}
   else link.removeAttribute('href');
   $('authorAnnouncement').hidden=false;modalChanged();$('authorPopupClose').focus();
  }
  async function showNext(){
   if(destroyed||open||pending||working||!native||!model.enabled||!model.popups||document.hidden||Date.now()<readyAt||isBusy())return;
   const now=Date.now(),item=(model.announcements||[]).find(x=>!attempted.has(x.id+':'+x.revision)&&Date.parse(x.startsAt)<=now&&now<Date.parse(x.endsAt));
   if(!item)return;attempted.add(item.id+':'+item.revision);pending=true;
   try{
    const result=await native.call('authorPopupShown',{id:item.id,revision:item.revision});
    if(result.accepted&&!destroyed&&model.enabled&&model.popups&&!document.hidden&&!isBusy())paintPopup(item);
   }catch(_){/* Promotions never interrupt core work with transport errors. */}
   finally{pending=false;window?.RoomyLanguageUI?.render();}
  }
  async function refresh(args={}){
   if(working||!native||destroyed)return;
   working=true;render();$('authorStatus').textContent='';
   try{
    const result=await native.call('authorContent',args);
    if(destroyed)return;model={...model,...result};if(!model.enabled||!model.popups)close();
   }catch(error){if('enabled'in args||'popups'in args)$('authorStatus').textContent=String(error.message||error);}
   finally{working=false;if(!destroyed){render();showNext();}}
  }
  $('authorEnabled')?.addEventListener('change',()=>refresh({enabled:$('authorEnabled').checked}));
  $('authorPopups')?.addEventListener('change',()=>refresh({popups:$('authorPopups').checked}));
  $('authorPopupClose')?.addEventListener('click',close);$('authorPopupSkip')?.addEventListener('click',close);
  $('authorPopupLink')?.addEventListener('click',close);
  function handleKey(event){
   if(!open)return false;
   if(event.key==='Escape'){event.preventDefault();close();return true;}
   if(event.key==='Tab'){
    const controls=[$('authorPopupClose'),$('authorPopupSkip'),$('authorPopupLink')].filter(x=>x&&!x.hidden&&!x.disabled);
    const index=controls.indexOf(document.activeElement),next=event.shiftKey?(index<=0?controls.length-1:index-1):(index+1)%controls.length;
    event.preventDefault();controls[next]?.focus();return true;
   }
   return false;
  }
  document.addEventListener('visibilitychange',()=>{if(document.hidden)close();else refresh({refresh:true});});
  const tick=window?.setInterval?.(()=>{if(!document.hidden&&!isBusy())refresh({refresh:true});},300000);
  const idle=window?.setInterval?.(showNext,1500);
  render();
  return {refresh,start:()=>refresh({refresh:true}),showNext,handleKey,close,
   get open(){return open;},get busy(){return pending||open||working;},
   destroy(){destroyed=true;window?.clearInterval?.(tick);window?.clearInterval?.(idle);close();}};
 }
 return {create,validURL};
});
