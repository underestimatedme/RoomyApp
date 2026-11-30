const test = require('node:test');
const assert = require('node:assert/strict');
const A = require('../web/automation-core.js');
test('scheduled scans and capacity alerts do not authorize automatic cleanup', () => {
 const form={title:'定时扫描',days:7,repeats:true,metric:'',mode:'confirm',scopeIDs:[]};
 assert.deepEqual(A.rulePayload(form), {...form,task:'scan'});
 for (const change of [{days:null},{days:1.5},{scopeIDs:['x']},{mode:'automatic',automaticConsent:true},
                       {type:'space',metric:'availableGB',threshold:20}]) {
   assert.throws(()=>A.rulePayload({...form,...change}));
 }
 const alert={title:'容量提醒',type:'space',metric:'availableGB',threshold:20,repeats:true};
 assert.deepEqual(A.rulePayload(alert), {title:'容量提醒',metric:'availableGB',threshold:20,repeats:true,mode:'confirm',scopeIDs:[]});
 assert.throws(()=>A.rulePayload({...alert,scopeIDs:['x']}));
 assert.throws(()=>A.rulePayload({...alert,mode:'automatic'}));
});
test('approval cannot include unseen items or use an expired or future preview', () => {
 const now=Date.now(), run={id:'r',token:'t',status:'awaitingConfirmation',updatedAt:new Date(now-1000).toISOString(),items:[{id:'a'}]};
 assert.deepEqual(A.approval(run,['a'],now).ids,['a']);
 assert.throws(()=>A.approval(run,['b'],now));
 assert.throws(()=>A.approval(run,[],now));
 assert.throws(()=>A.approval({...run,updatedAt:new Date(now-86401000).toISOString()},['a'],now));
 assert.throws(()=>A.approval({...run,status:'running'},['a'],now));
});
test('rendered scope paths are escaped',()=>assert.equal(A.escape('<a "x">'), '&lt;a &quot;x&quot;&gt;'));

test('automation state word is short and the long status sentence lives in 详情', () => {
 const fs=require('node:fs'),path=require('node:path');
 const js=fs.readFileSync(path.join(__dirname,'../web/automation.js'),'utf8');
 assert.match(js,/automationStateDetail/);
 assert.match(js,/\$\('automationState'\)\.textContent=/);
 // 开关文字不再把磁盘用量等长句塞进首屏状态词
 assert.doesNotMatch(js,/\$\('automationState'\)\.textContent=`/);
 const html=fs.readFileSync(path.join(__dirname,'../web/index.html'),'utf8');
 const panel=html.match(/<section class="card set-block" id="automationPanel"[\s\S]*?<\/section>/)[0];
 assert.ok(panel.indexOf('id="automationStateDetail"')>panel.indexOf('<summary>历史记录与系统设置</summary>'));
 assert.ok(panel.indexOf('id="automationState"')<panel.indexOf('<summary>历史记录与系统设置</summary>'));
});
