const test = require('node:test');
const assert = require('node:assert/strict');
const Core = require('../web/cleanup-core.js');
const UI = require('../web/preferences-ui.js');

const entry = (id, group, size, score = 0) => ({id, group, category:'cache', title:id, size,
  tier:'rebuildable', selectable:true, reversible:true, risk:'green', defaultChecked:false,
  preference:score ? {score,reason:'learned'} : null});

test('learned preferences never change default selection', () => {
  const entries = [entry('big','A',100),entry('other','B',90,1),entry('usual','A',10,1),entry('kept','A',110,-1)];
  assert.ok(entries.every(e=>!Core.isDefaultSelected(e)));
  assert.deepEqual(Core.mergeChecked(entries,new Set(),new Set()),new Set());
});

function fixture(call) {
  const nodes=new Map();
  const document={getElementById(id){if(!nodes.has(id))nodes.set(id,{innerHTML:'',textContent:'',checked:false,disabled:false,
    addEventListener(name,fn){this[name]=fn;}});return nodes.get(id);}};
  const changes=[];
  const ui=UI.create({document,native:{call},confirm:()=>true,onChange:value=>changes.push(value)});
  return {ui,nodes,changes};
}

test('default enabled comes from native state; toggle and reset refresh advice without changing protections',async()=>{
  const calls=[];let enabled=true;
  const f=fixture(async(method,args={})=>{calls.push([method,args]);if(typeof args.enabled==='boolean')enabled=args.enabled;
    return {enabled,available:true,rows:[],entries:[]};});
  await f.ui.open();assert.equal(f.nodes.get('preferencesEnabled').checked,true);
  f.nodes.get('preferencesEnabled').checked=false;
  await f.nodes.get('preferencesEnabled').change();
  assert.equal(f.changes.at(-1).enabled,false);
  await f.nodes.get('preferencesReset').click();
  assert.equal(f.nodes.get('preferencesEnabled').checked,false);
  assert.deepEqual(calls.at(-1),['cleanupPreferences',{reset:true}]);
  assert.ok(calls.every(([method])=>method==='cleanupPreferences'));
});

test('rows escape untrusted filenames and unavailable state cannot claim learning is enabled',async()=>{
  let available=true;
  const f=fixture(async()=>available?{enabled:true,available:true,rows:[{title:'<img src=x>',path:'<script>',cleanupDays:2,
    owner:'tool',kind:'cache',lastAt:'2026-10-26T00:00:00Z',reason:'<unsafe>'}],entries:[]}:
    {available:false,warning:'broken',rows:[],entries:[]});
  await f.ui.open();assert.match(f.nodes.get('preferencesRows').innerHTML,/&lt;img/);
  assert.doesNotMatch(f.nodes.get('preferencesRows').innerHTML,/<script>|<img/);
  available=false;await f.ui.open();assert.equal(f.nodes.get('preferencesEnabled').disabled,true);
  assert.equal(f.nodes.get('preferencesEnabled').checked,false);
  assert.match(f.nodes.get('preferencesStatus').textContent,/broken/);
});

test('failed settings request clears stale advisory display and restores actual checkbox state',async()=>{
  let fail=false;
  const f=fixture(async()=>{if(fail)throw Error('unavailable');return {enabled:true,available:true,rows:[],entries:[]};});
  await f.ui.open();fail=true;f.nodes.get('preferencesEnabled').checked=false;
  await f.nodes.get('preferencesEnabled').change();
  assert.equal(f.changes.at(-1).available,false);
  assert.equal(f.nodes.get('preferencesEnabled').disabled,true);
});

test('preference refresh clears stale cached hints and cannot replace execution fields',()=>{
  const entries=[entry('cached','A',10,1)];
  const updated=UI.applyAdvice(entries,{available:true,enabled:false,entries:[{id:'cached',selectable:false,defaultChecked:true,preference:{score:1}}]});
  assert.equal(updated[0].preference,null);
  assert.equal(updated[0].selectable,true);
  assert.equal(updated[0].defaultChecked,false);
  assert.equal(UI.applyAdvice(entries,{available:false})[0].preference,null);
});

const tierRow = (keyID, origin, extra = {}) => ({keyID, label:'npm · tool-cache', tier:'obsolete', tierTitle:'放心清', fromTier:'rebuildable',
  fromTierTitle:'可选清', origin, originText:origin === 'manual' ? '你调整过' : 'Roomy 按你的习惯调整', reason:origin === 'manual' ? '你调整过' : '连续清理', at:'2026-10-26T00:00:00Z', ...extra});

test('tier adjustments render one row and one undo button each; undo and reset go through the bridge',async()=>{
  const calls=[];let overrides=[tierRow('manual-key','manual'),tierRow('learned-key','learned',{label:'<b>go</b>'})];const entriesSeen=[];
  const f=fixture(async(method,args={})=>{calls.push([method,args]);
    if(method==='cleanupTierUndo')overrides=overrides.filter(o=>o.keyID!==args.keyID);
    if(method==='cleanupTierResetManual')overrides=overrides.filter(o=>o.origin!=='manual');
    if(method==='cleanupPreferences')return {enabled:true,available:true,rows:[],entries:[],tierOverrides:{overrides,history:[tierRow('x','manual',{reason:'撤销手动调整'})]}};
    return {overrides,history:[],entries:[{id:'e1',tier:'rebuildable'}]};});
  await f.ui.open();
  const html=f.nodes.get('tierRows').innerHTML;
  assert.equal((html.match(/data-action="undoTier"/g)||[]).length,2);
  assert.equal((html.match(/class="record-row"/g)||[]).length,2);
  assert.match(html,/放心清/);assert.match(html,/可选清/);assert.match(html,/你调整过/);assert.match(html,/Roomy 按你的习惯调整/);
  assert.match(html,/&lt;b&gt;go/);assert.doesNotMatch(html,/<b>go/);
  assert.match(f.nodes.get('tierHistory').innerHTML,/撤销手动调整/);
  const event=keyID=>({target:{closest:()=>({dataset:{action:'undoTier',id:keyID}})}});
  await f.nodes.get('tierRows').click(event('manual-key'));
  assert.deepEqual(calls.find(([m])=>m==='cleanupTierUndo'),['cleanupTierUndo',{keyID:'manual-key'}]);
  assert.equal((f.nodes.get('tierRows').innerHTML.match(/data-action="undoTier"/g)||[]).length,1);
  assert.deepEqual(f.changes.at(-1).tierEntries,[{id:'e1',tier:'rebuildable'}]);
  await f.nodes.get('tierReset').click();
  assert.deepEqual(calls.at(-1),['cleanupTierResetManual',{}]);
  assert.equal((f.nodes.get('tierRows').innerHTML.match(/data-action="undoTier"/g)||[]).length,1);
});

test('reset of manual adjustments asks first and does nothing when declined',async()=>{
  const calls=[];const nodes=new Map();
  const document={getElementById(id){if(!nodes.has(id))nodes.set(id,{innerHTML:'',textContent:'',checked:false,disabled:false,addEventListener(n,fn){this[n]=fn;}});return nodes.get(id);}};
  const asked=[];
  UI.create({document,native:{call:async(m,a={})=>{calls.push(m);return {enabled:true,available:true,rows:[],entries:[],tierOverrides:{overrides:[tierRow('k','manual')],history:[]}};}},
    confirm:text=>{asked.push(text);return false;}}).open();
  await new Promise(r=>setTimeout(r,0));
  await nodes.get('tierReset').click();
  assert.equal(asked.length,1);assert.match(asked[0],/手动调整/);
  assert.ok(!calls.includes('cleanupTierResetManual'));
});

test('empty tier adjustments show a hint and disable the reset button',async()=>{
  const f=fixture(async()=>({enabled:true,available:true,rows:[],entries:[],tierOverrides:{overrides:[],history:[]}}));
  await f.ui.open();
  assert.match(f.nodes.get('tierRows').innerHTML,/还没有档位调整/);
  assert.equal(f.nodes.get('tierReset').disabled,true);
});

test('empty hints use the page\'s padded empty-state style',async()=>{
  // 没有样式的 <p class="empty"> 会贴着卡片边框
  const f=fixture(async()=>({enabled:true,available:true,rows:[],entries:[],tierOverrides:{overrides:[],history:[]}}));
  await f.ui.open();
  for(const id of ['tierRows','tierHistory','preferencesRows']){
    const html=f.nodes.get(id).innerHTML;
    assert.match(html,/<p class="empty-state">/,id);
    assert.doesNotMatch(html,/class="empty"/,id);
  }
});

test('an unreadable adjustment store is not shown as "no adjustments"',async()=>{
  let available=false;
  const f=fixture(async()=>available?{enabled:true,available:true,rows:[],entries:[],tierOverrides:{overrides:[],history:[]}}
    :{available:false,warning:'broken',rows:[],entries:[],tierOverrides:{overrides:[],history:[]}});
  await f.ui.open();
  assert.match(f.nodes.get('tierRows').innerHTML,/档位调整记录暂时无法读取/);
  assert.doesNotMatch(f.nodes.get('tierRows').innerHTML,/还没有档位调整/);
  assert.equal(f.nodes.get('tierReset').disabled,true);
  available=true;await f.ui.open();
  assert.match(f.nodes.get('tierRows').innerHTML,/还没有档位调整/);
});

test('habits status line stays a short word and counts tier adjustments; the explanation is static in 详情',async()=>{
  const f=fixture(async()=>({enabled:true,available:true,rows:[],entries:[],tierOverrides:{overrides:[tierRow('a','manual'),tierRow('b','learned')],history:[]}}));
  await f.ui.open();
  const text=f.nodes.get('preferencesStatus').textContent;
  assert.ok(text.length<=14,text);assert.match(text,/已开启/);assert.match(text,/2/);
  const off=fixture(async()=>({enabled:false,available:true,rows:[],entries:[],tierOverrides:{overrides:[],history:[]}}));
  await off.ui.open();assert.match(off.nodes.get('preferencesStatus').textContent,/^已关闭$/);
  assert.doesNotMatch(off.nodes.get('preferencesStatus').textContent,/[。，；]/);
});
