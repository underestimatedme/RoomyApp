// Language changes only presentation. Save first, then reload once while idle; never initiate a scan.
(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;else root.LanguageUI=api;})(typeof globalThis!=='undefined'?globalThis:this,()=>{
  'use strict';
  function create({document,i18n,native,isBusy=()=>false,reload=()=>location.reload()}){
    const select=document.getElementById('languageChoice'),status=document.getElementById('languageStatus');
    if(!select||!i18n)return {render(){}};
    let saving=false;
    const message=(zh,en)=>i18n.language==='en'?en:zh;
    function render(){select.value=i18n.selection;select.disabled=saving||isBusy();}
    select.addEventListener('change',async()=>{
      const value=select.value;
      if(saving||isBusy()){render();return;}
      saving=true;render();status.textContent=message('正在切换语言…','Changing language…');
      try{
        if(native)await native.call('languageSet',{selection:value});
        i18n.setSelection(value);i18n.markLanguageReload();reload();
      }catch(error){status.textContent=i18n.nativeText(error.message);saving=false;render();}
    });
    render();return {render,get busy(){return saving;}};
  }
  return {create};
});
