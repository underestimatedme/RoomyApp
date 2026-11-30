const test = require('node:test');
const assert = require('node:assert/strict');
const M = require('../web/management-core.js');

test('app search supports name and bundle ID, and running filter preserves source inventory', () => {
  const apps = [{id:'a',title:'Editor',bundleID:'com.sample.editor',path:'/Applications/Editor.app',size:10,running:true},
    {id:'b',title:'Other',bundleID:'com.other.app',path:'/Applications/Other.app',size:20,running:false}];
  assert.deepEqual(M.appResults(apps,{query:'SAMPLE EDITOR',filter:'running'}).map(a=>a.id),['a']);
  assert.deepEqual(M.appResults(apps,{sort:'size'}).map(a=>a.id),['b','a']);
  assert.equal(apps[0].id,'a');
});

test('uninstall confirmation includes selected user data and excludes protected/stale selections', () => {
  const parts=[{role:'bundle',entry:{id:'app',title:'App',size:10,selectable:true}},
    {role:'data',entry:{id:'data',title:'Preferences',size:20,selectable:true}},
    {role:'data',entry:{id:'guard',size:30,selectable:false,userProtected:true}}];
  const s=M.uninstallSelection(parts,new Set(['app','data','guard','old']));
  assert.deepEqual(s.ids,['app','data']); assert.equal(s.bytes,30); assert.equal(s.dataCount,1);
  assert.match(M.uninstallConfirm('Example',s),/Preferences|登录|配置/);
});
