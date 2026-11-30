const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const CleanupCore = require('../web/cleanup-core.js');
const TilesCore = require('../web/tiles-core.js');
const RoomyCore = require('../web/roomy-core.js');
const HomeUI = require('../web/home-ui.js');

// Run the real page event handlers with only DOM and native I/O replaced.
// Test state is exposed in the test VM, never in the shipped page.
// 方块主页本身的行为在 home-page.test.js；这里测页面其余部分（代码目录、确认面板、导出、保护、恢复、换档）。
function page(nativeCall, confirmation = true) {
  const elements = new Map();
  const events = {};
  const alerts = [];
  const questions = [];
  const element = (id) => {
    if (!elements.has(id)) elements.set(id, { textContent: '', innerHTML: '', hidden: false, className: '', title: '',
      disabled: false, style: {}, dataset: {}, value: '', setAttribute() {}, focus() {}, addEventListener(name, handler) { this[name] = handler; } });
    return elements.get(id);
  };
  const document = { getElementById: element, documentElement: { dataset: {} },
    querySelectorAll: () => [], addEventListener: (name, handler) => { events[name] = handler; } };
  const context = vm.createContext({ document, CleanupCore, TilesCore, RoomyCore, HomeUI, window: { native: { available: true } },
    native: { call: nativeCall, on() {} }, confirm: question => { questions.push(question); return confirmation; }, alert: x => alerts.push(x), location: { hash: '' }, setTimeout() { return 0; }, clearTimeout() {} });
  const html = fs.readFileSync(path.join(__dirname, '../web/index.html'), 'utf8');
  const script = html.match(/<script>\s*([\s\S]*?)<\/script>/)[1]
    .replace('  start();', '  globalThis.view = { state, scan, apply, render, home, moveEntries, acceptReport, restoreItem, protectItem, saveCodeRoot, chooseCodeRoot, removeCodeRoot, start, openRootPicker, closeSheet };');
  vm.runInContext(script, context);
  return { ...context.view, element, events, alerts, questions };
}

// 腾出 opens the confirmation sheet; tick every acknowledgement it asks for, then confirm.
async function confirmRun(p) {
  const html = p.element('sheetBody').innerHTML;
  for (const [, ack] of html.matchAll(/data-ack="([^"]+)"/g)) p.events.change({ target: { dataset: { ack }, checked: true } });
  p.events.click({ target: { closest: s => s === '[data-confirm-run]' ? { dataset: {} } : null } });
  for (let i = 0; i < 3; i++) await new Promise(r => setImmediate(r));
}


test('manual code path is persisted then rescanned and old cleanup selection is invalidated', async () => {
  const calls = [];
  const p = page(async (method, args) => {
    calls.push([method, JSON.parse(JSON.stringify(args || {}))]);
    if (method === 'cleanupCodeRootAdd') return { manual: [{ path: '/work/Code With Spaces', state: 'available', reason: 'saved' }], automatic: [], effective: ['/work/Code With Spaces'], warnings: [] };
    assert.equal(method, 'cleanupScan'); return { entries: [], scanning: false, generation: 1 };
  });
  Object.assign(p.state, { scanning: false, checked: new Set(['old']), review: { token: 'old' } });
  p.element('codeRootPath').value = '/work/Code With Spaces';
  await p.saveCodeRoot();
  assert.deepEqual(calls.map(c => c[0]), ['cleanupCodeRootAdd', 'cleanupScan']);
  assert.deepEqual(calls[0][1], { paths: ['/work/Code With Spaces'] });
  assert.equal(p.state.checked.size, 0);
  assert.equal(p.state.review, null);
  assert.match(p.element('codeRootManual').innerHTML, /Code With Spaces/);
});

test('cancelled directory picker leaves scope and selections unchanged', async () => {
  const calls = [];
  const p = page(async method => { calls.push(method); assert.equal(method, 'cleanupCodeRootChoose'); return { cancelled: true }; });
  Object.assign(p.state, { scanning: false, checked: new Set(['keep']) });
  await p.chooseCodeRoot();
  assert.deepEqual(calls, ['cleanupCodeRootChoose']);
  assert.equal(p.state.checked.has('keep'), true);
});

test('removing a configured code path never invokes a cleanup operation', async () => {
  const calls = [];
  const p = page(async (method, args) => {
    calls.push(method);
    if (method === 'cleanupCodeRootRemove') { assert.equal(args.path, '/work/old'); return { manual: [], automatic: [], effective: [], warnings: [] }; }
    assert.equal(method, 'cleanupScan'); return { entries: [], scanning: false, generation: 1 };
  });
  p.state.scanning = false;
  await p.removeCodeRoot('/work/old');
  assert.deepEqual(calls, ['cleanupCodeRootRemove', 'cleanupScan']);
});

test('cleanup reports excluded roots and lets the user reselect them explicitly', () => {
  const p = page(async () => assert.fail('opening the picker must not write a selection'));
  const root = '/opt/example';
  p.apply({ entries: [], scanning: false, generation: 1, codeRootWarnings: [root + '：位置已变化'],
    rootSettings: { chosen: true, manual: [{ path: root, state: 'changed' }], automatic: [], warnings: [] } });
  assert.equal(p.element('homeRootWarning').hidden, false);
  assert.match(p.element('homeRootWarningText').textContent, /未纳入.*\/opt\/example/);
  p.element('homeRootReselect').click();
  assert.equal(p.state.sheet, 'roots');
  assert.ok(p.state.rootPick.candidates.includes(root));
  assert.equal(p.state.rootPick.checked.has(root), false);
  p.closeSheet();
  p.apply({ entries: [], scanning: false, generation: 2, codeRootWarnings: [], rootSettings: { manual: [], warnings: [] } });
  assert.equal(p.element('homeRootWarning').hidden, true);
});

test('a successful root rescan clears an obsolete directory warning', async () => {
  const p = page(async method => {
    assert.equal(method, 'cleanupScan');
    return { entries: [], scanning: false, generation: 2, codeRootWarnings: [], rootSettings: { manual: [], automatic: [], warnings: [] } };
  });
  Object.assign(p.state, { scanning: false, rootError: '目录暂时无法访问' });
  await p.scan(false);
  assert.equal(p.element('codeRootError').textContent, '');
});


test('irreversible cleanup stays in the confirmation sheet until confirmed; cancel and Escape run nothing', async () => {
  const p = page(async () => assert.fail('opening or cancelling the sheet reached native execution'));
  Object.assign(p.state, { scanning: false, entries: [{ id: 'model', title: 'Model', size: 4e9, selectable: true, reversible: false }], checked: new Set(['model']) });
  await p.element('homeRun').click();
  assert.equal(p.state.sheet, 'confirm');
  assert.equal(p.element('sheet').hidden, false);
  assert.match(p.element('sheetBody').innerHTML, /永久删除：4\.0 GB（找不回）/);
  assert.equal(p.questions.length, 0);
  p.events.click({ target: { closest: s => s === '[data-close]' ? { dataset: {} } : null } });
  assert.equal(p.state.sheet, null);
  assert.equal(p.element('sheet').hidden, true);
  await p.element('homeRun').click();
  p.events.keydown({ key: 'Escape' });
  assert.equal(p.state.sheet, null);
  assert.equal(p.state.running, false);
});

test('cancelled permanent deletion keeps pending trash and never executes', async () => {
  const p = page(async () => assert.fail('cancelled purge reached native execution'), false);
  Object.assign(p.state, { scanning: false, pending: { count: 1, size: 4e9 } });
  await p.element('purge').click();
  assert.equal(p.state.pending.count, 1);
  assert.equal(p.state.running, false);
});


test('protecting a row uses the native response and removes its selection', async () => {
  const p = page(async (method, args) => {
    assert.equal(method, 'cleanupProtect');
    assert.deepEqual(JSON.parse(JSON.stringify(args)), { id: 'a', protected: true });
    return { protections: [{ id: 'a', title: 'cache' }], entries: [{ id: 'a', title: 'cache', size: 10, selectable: false, userProtected: true }] };
  });
  Object.assign(p.state, { scanning: false, entries: [{ id: 'a', title: 'cache', size: 10, selectable: true }], checked: new Set(['a']) });
  await p.protectItem('a', true);
  assert.equal(p.state.checked.has('a'), false);
  assert.equal(p.state.entries[0].userProtected, true);
});

test('cleanup excludes protected and nonselectable ids even if checked state is stale', async () => {
  let executed;
  const p = page(async (method, args) => {
    if (method === 'cleanupRun') {
      executed = Array.from(args.ids);
      return { outcomes: [{ id: 'a', ok: true }], freed: 0, trashed: 10 };
    }
    if (method === 'cleanupScan') return { entries: [], categories: [], generation: 2, scanning: false };
    assert.fail(method);
  });
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'a', title: 'cache', size: 10, selectable: true, reversible: true },
    { id: 'b', title: 'protected', size: 20, selectable: false, userProtected: true }
  ], checked: new Set(['a', 'b']) });
  await p.element('homeRun').click();
  assert.equal(executed, undefined, 'the sheet opens first');
  await confirmRun(p);
  assert.deepEqual(executed, ['a']);
});

test('cancelled restore never calls native and failed restore retains recoverable content', async () => {
  const cancelled = page(async () => assert.fail('cancelled restore executed'), false);
  cancelled.state.recoverable = [{ id: 'old', title: 'sample', originalPath: '/projects/cache', canRestore: true }];
  await cancelled.restoreItem('old');
  assert.equal(cancelled.state.recoverable.length, 1);
  const failed = page(async (method) => {
    assert.equal(method, 'cleanupRestore');
    throw new Error('原位置已有同名内容，未覆盖');
  });
  failed.state.recoverable = [{ id: 'old', title: 'sample', originalPath: '/projects/cache', canRestore: true }];
  await failed.restoreItem('old');
  assert.equal(failed.state.recoverable.length, 1);
  assert.match(failed.alerts[0], /未覆盖/);
  assert.equal(failed.state.running, false);
});



test('review export includes every selection but never protected rows or cleanup execution', async () => {
  const calls = [];
  const p = page(async (method, args) => {
    calls.push(method);
    assert.equal(method, 'cleanupExport');
    assert.deepEqual(Array.from(args.ids), ['a', 'b']);
    return { cancelled: false, token: 'review-1', path: '/sample/review.md' };
  });
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'a', title: 'Go cache', size: 10, selectable: true, reversible: true },
    { id: 'b', title: 'uv cache', size: 20, selectable: true, reversible: true },
    { id: 'c', title: 'protected', size: 30, selectable: false, userProtected: true }
  ], checked: new Set(['a', 'b', 'c']) });
  p.render();
  assert.equal(p.element('exportReview').disabled, false);
  assert.equal(typeof p.element('exportReview').click, 'function', 'export button must be wired');
  await p.element('exportReview').click();
  assert.deepEqual(calls, ['cleanupExport']);
  assert.match(p.element('reviewStatus').textContent, /已导出/);
  p.state.checked.delete('b'); p.render();
  assert.equal(p.element('homeRun').disabled, true);
  assert.match(p.element('reviewStatus').textContent, /重新导出/);
  await p.element('homeRun').click();
  assert.deepEqual(calls, ['cleanupExport']);
});

test('cancelled or failed export never says exported; stale scans cannot export', async () => {
  let calls = 0;
  const p = page(async () => { calls++; return { cancelled: true }; });
  Object.assign(p.state, { scanning: false, fromCache: true, entries: [{ id: 'a', selectable: true, size: 1 }], checked: new Set(['a']) });
  p.render();
  assert.equal(p.element('exportReview').disabled, true);
  assert.equal(typeof p.element('exportReview').click, 'function');
  await p.element('exportReview').click();
  assert.equal(calls, 0);
  p.state.fromCache = false; p.render();
  await p.element('exportReview').click();
  assert.equal(calls, 1);
  assert.doesNotMatch(p.element('reviewStatus').textContent, /已导出/);
});

test('unchanged exported selection passes its review token and still asks for confirmation', async () => {
  const calls = [];
  const p = page(async (method, args) => {
    calls.push(method);
    if (method === 'cleanupExport') return { cancelled: false, token: 'checked-review', path: '/sample/review.md' };
    if (method === 'cleanupRun') {
      assert.deepEqual(JSON.parse(JSON.stringify(args)), { ids: ['a'], reviewToken: 'checked-review' });
      return { outcomes: [], freed: 0, trashed: 0 };
    }
    if (method === 'cleanupScan') return { entries: [], categories: [], generation: 2, scanning: false };
    assert.fail(method);
  });
  Object.assign(p.state, { scanning: false, entries: [{ id: 'a', size: 10, selectable: true, reversible: true }], checked: new Set(['a']) });
  await p.element('exportReview').click();
  p.render();
  assert.equal(p.element('homeRun').disabled, false, 'rendering again does not change the review');
  await p.element('homeRun').click();
  assert.deepEqual(calls, ['cleanupExport']);
  assert.match(p.element('sheetCap').textContent, /核实.*全部已选项/);
  await confirmRun(p);
  assert.deepEqual(calls, ['cleanupExport', 'cleanupRun', 'cleanupScan']);
});

test('failed re-export retains invalidation and a new scan invalidates a successful review', async () => {
  let fail = false;
  const p = page(async method => {
    if (method === 'cleanupExport') {
      if (fail) throw new Error('保存失败');
      return { cancelled: false, token: 'r', path: '/sample/review.md' };
    }
    if (method === 'cleanupScan') throw new Error('scan failed');
    assert.fail(method);
  });
  Object.assign(p.state, { scanning: false, entries: [{ id: 'a', size: 10, selectable: true, reversible: true }], checked: new Set(['a']) });
  await p.element('exportReview').click();
  p.state.entries[0].size = 20; p.render();
  assert.equal(p.element('homeRun').disabled, true);
  fail = true; await p.element('exportReview').click();
  assert.equal(p.element('homeRun').disabled, true);
  assert.match(p.alerts[0], /保存失败/);
  fail = false; await p.element('exportReview').click();
  assert.equal(p.element('homeRun').disabled, false);
  await p.scan(false);
  assert.equal(p.element('homeRun').disabled, true);
  assert.match(p.element('reviewStatus').textContent, /重新导出/);
});


test('code-root settings sit inside the 扫描权限 block as scan scope, folded into its 详情', () => {
  const html = fs.readFileSync(path.join(__dirname, '../web/index.html'), 'utf8');
  const block = html.match(/<section class="card set-block" id="scanBlock"[\s\S]*?<\/section>/)[0];
  const details = block.slice(block.indexOf('<summary>详情</summary>'));
  for (const id of ['codeRootPath', 'codeRootAdd', 'codeRootChoose', 'codeRootError', 'codeRootManual', 'codeRootAutomatic'])
    assert.ok(details.includes(`id="${id}"`), id);
});


test('the available total counts nested paths once and leaves size estimates out', () => {
  const p = page(async () => assert.fail('rendering must not execute native actions'));
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'outer', path: '/cache/go', size: 10e9, tier: 'obsolete', selectable: true, reversible: false, category: 'other' },
    { id: 'nested', path: '/cache/go/mod', size: 4e9, tier: 'obsolete', selectable: true, reversible: true, category: 'other' },
    { id: 'approx', path: '/cache/pnpm', size: 5e9, tier: 'rebuildable', selectable: true, reversible: false, estimateIsApprox: true, category: 'other' },
    { id: 'volume', size: 3e9, tier: 'obsolete', selectable: true, reversible: false, category: 'other' },
    { id: 'review', path: '/cache/other', size: 50e9, tier: 'review', selectable: true, reversible: true, category: 'other' },
  ] });
  p.render();
  assert.equal(p.element('homeAvailable').textContent, '13.0 GB');
});

test('purge reports the measured native result and clears the pending trash icon', async () => {
  const p = page(async (method) => {
    assert.equal(method, 'cleanupPurge');
    return { removed: 1, failed: [], freed: 4e9, pendingTrash: { count: 0, size: 0 }, disk: { free: 9e9, total: 100e9 } };
  });
  Object.assign(p.state, { scanning: false, pending: { count: 1, size: 4e9 } });
  p.render();
  assert.equal(p.element('purge').hidden, false);
  assert.equal(p.element('purgeCount').textContent, '1');
  await p.element('purge').click();
  // 结果不再进横幅：主页只闪一个短状态，详细的文字在记录抽屉的最近操作里
  assert.equal(p.element('feedback').textContent, '');
  assert.match(p.element('homeToast').innerHTML, /4\.0 GB/);
  assert.match(p.element('historyRows').innerHTML, /已永久删除 1 项.*磁盘实际多出 4\.0 GB/);
  assert.equal(p.element('purge').hidden, true);
});

test('failed scan keeps retry available, shows the error icon and keeps stale cleanup blocked', async () => {
  let attempts = 0;
  const p = page(async method => {
    assert.equal(method, 'cleanupScan');
    if (++attempts === 1) throw new Error('试用已结束');
    return { entries: [], categories: [], generation: 2, scanning: false };
  });
  Object.assign(p.state, { fromCache: true,
    entries: [{ id: 'a', title: 'cache', size: 10, selectable: true, reversible: true }], checked: new Set(['a']) });
  await p.scan();
  assert.equal(p.element('homeRefresh').disabled, false);
  assert.equal(p.element('homeRun').disabled, true);
  p.render();
  // 扫描错误不再进横幅：顶栏出警示图标，原因在点开的浮层里
  assert.doesNotMatch(p.element('feedback').textContent, /试用已结束/);
  assert.equal(p.element('homeAlertBtn').hidden, false);
  p.element('homeAlert').hidden = true;   // 这里的假 DOM 不读静态标记里的 hidden
  p.element('homeAlertBtn').click();
  assert.match(p.element('homeAlert').innerHTML, /试用已结束/);
  await p.scan();
  assert.equal(p.element('homeAlertBtn').hidden, true);
  assert.equal(p.state.scanning, false);
});

const tierEntry = (id, tier, extra = {}) => ({ id, title: id, size: 10, tier, selectable: true, reversible: true,
  risk: 'green', category: 'other', group: 'G', defaultChecked: tier === 'obsolete', ...extra });

test('moveEntries to 放心清 moves every row, reports keyless rows and checks them', async () => {
  const calls = [];
  const rows = [tierEntry('k1', 'rebuildable', { preferenceKey: 'p1' }), tierEntry('k2', 'rebuildable', { preferenceKey: 'p2' }),
    tierEntry('nokey', 'rebuildable')];
  const moved = new Set();
  const p = page(async (method, args) => {
    const a = JSON.parse(JSON.stringify(args));
    calls.push([method, a]);
    assert.equal(method, 'cleanupTierSet'); assert.equal(a.tier, 'obsolete');
    moved.add(a.id);
    return { remembered: a.id !== 'nokey', entries: rows.map(r => moved.has(r.id) ? { ...r, tier: 'obsolete', defaultChecked: true } : r) };
  });
  Object.assign(p.state, { scanning: false, entries: rows, checked: new Set(['nokey']), touched: new Set(['k1', 'nokey']) });
  await p.moveEntries(rows, 'obsolete');
  assert.deepEqual(calls.map(c => c[1].id).sort(), ['k1', 'k2', 'nokey']);
  assert.match(p.element('feedback').textContent, /已移 3 项到「放心清」/);
  assert.match(p.element('feedback').textContent, /有 1 项无法归类，只对本次生效/);
  assert.deepEqual([...p.state.checked].sort(), ['k1', 'k2', 'nokey']);
  assert.ok(p.state.entries.every(e => e.tier === 'obsolete'));
  assert.equal(p.state.touched.has('k1'), false); assert.equal(p.state.touched.has('nokey'), false);
  assert.equal(p.state.running, false);
});

test('moving rows out of 放心清 unchecks them', async () => {
  const calls = [];
  const rows = [tierEntry('old', 'obsolete')];
  const p = page(async (method, args) => {
    calls.push([method, JSON.parse(JSON.stringify(args))]);
    return { remembered: true, entries: [{ ...rows[0], tier: 'review', defaultChecked: false }] };
  });
  Object.assign(p.state, { scanning: false, entries: rows, checked: new Set(['old']) });
  await p.moveEntries(rows, 'review');
  assert.deepEqual(calls, [['cleanupTierSet', { id: 'old', tier: 'review' }]]);
  assert.equal(p.state.checked.has('old'), false);
  assert.equal(p.state.entries[0].tier, 'review');
});

test('locked and protected rows never reach cleanupTierSet and the feedback says why', async () => {
  const p = page(async () => assert.fail('locked rows must never reach cleanupTierSet'));
  const rows = [tierEntry('lock', 'locked', { selectable: false, lockReason: '正在使用' }),
    tierEntry('prot', 'locked', { userProtected: true, selectable: false })];
  Object.assign(p.state, { scanning: false, entries: rows });
  await p.moveEntries(rows, 'obsolete');
  await p.moveEntries(rows, 'locked');
  assert.match(p.element('feedback').textContent, /不能删的项目不能换档/);
});

test('a group with a protected member skips it and says why', async () => {
  const calls = [];
  const rows = [tierEntry('a', 'review'), tierEntry('x', 'review', { selectable: false, userProtected: true })];
  const p = page(async (method, args) => { calls.push(args.id); return { remembered: true, entries: rows.map(r => r.id === 'a' ? { ...r, tier: 'rebuildable' } : r) }; });
  Object.assign(p.state, { scanning: false, entries: rows });
  await p.moveEntries(rows, 'rebuildable');
  assert.deepEqual(calls, ['a']);
  assert.match(p.element('feedback').textContent, /不能删的项目不能换档/);
});

test('an unchanged response is not a failure and does not touch checks or tiers', async () => {
  const rows = [tierEntry('old', 'obsolete')];
  const p = page(async () => ({ unchanged: true, notice: '已经在这一档' }));
  Object.assign(p.state, { scanning: false, entries: rows, checked: new Set(['old']), touched: new Set(['old']) });
  await p.moveEntries(rows, 'obsolete');
  assert.match(p.element('feedback').textContent, /已经在这一档/);
  assert.doesNotMatch(p.element('feedback').textContent, /无法归类/);
  assert.deepEqual([...p.state.checked], ['old']);
  assert.equal(p.state.touched.has('old'), true);
  assert.equal(p.state.entries[0].tier, 'obsolete');
});

test('a refused move surfaces the native message and the rest still move', async () => {
  const rows = [tierEntry('held', 'review'), tierEntry('ok', 'review')];
  const p = page(async (method, args) => {
    if (args.id === 'held') throw new Error('该项目正处于安全保留，不能换档');
    return { remembered: true, entries: rows.map(r => r.id === 'ok' ? { ...r, tier: 'rebuildable' } : r) };
  });
  Object.assign(p.state, { scanning: false, entries: rows });
  await p.moveEntries(rows, 'rebuildable');
  assert.match(p.element('feedback').textContent, /安全保留/);
  assert.equal(p.state.entries.find(e => e.id === 'ok').tier, 'rebuildable');
});

test('health findings that outrun their list wait for it; older ones are ignored; the icon shows a dot', async () => {
  const health = [{ id: 'swap', title: '交换空间快满了' }];
  const p = page(async method => { assert.equal(method, 'cleanupScan'); return { entries: [], scanning: false, generation: 5 }; });
  p.state.generation = 4;
  p.acceptReport({ generation: 5, health });
  p.acceptReport({ generation: 3, health: [{ id: 'old' }] });
  assert.equal(p.state.health, undefined, 'next-scan findings wait for their list; older ones are dropped');
  await p.scan();
  assert.equal(p.state.health.length, 1);
  assert.match(p.element('homeHealth').className, /\bdot\b/);
  p.acceptReport({ generation: 5, health: [] });
  assert.doesNotMatch(p.element('homeHealth').className, /\bdot\b/);
});

test('the old cleanup list, report blocks, layout switch and footer are gone from the page', () => {
  const html = fs.readFileSync(path.join(__dirname, '../web/index.html'), 'utf8');
  for (const gone of ['cleanupView', 'reportHead', 'reportTail', 'tierCards', 'listView', 'cardsView', 'layoutSeg', 'id="search"',
    'id="filter"', 'selectVisible', 'hiddenSelection', 'capacityGap', 'qualifiedSpace', 'id="run"', '<footer', 'move-menu', 'data-move-to'])
    assert.ok(!html.includes(gone), gone);
  for (const kept of ['id="sheet"', 'id="homeRun"', 'id="exportReview"', 'id="purge"', 'id="codeRootPath"', 'async function moveEntries'])
    assert.ok(html.includes(kept), kept);
});

// 首次启动：先选代码目录（可以多个或一个都不选），确认前不扫描；选中的就是扫描范围
const tick = async () => { for (let i = 0; i < 4; i++) await new Promise(r => setImmediate(r)); };
const clickOn = (p, selector) => p.events.click({ target: { closest: s => s === selector ? { dataset: {} } : null } });
function firstRunPage(settings, extra = {}) {
  const calls = [];
  const p = page(async (method, args) => {
    calls.push([method, JSON.parse(JSON.stringify(args || {}))]);
    if (method === 'cleanupCodeRoots') return settings;
    if (method === 'cleanupCached') return null;
    if (method in extra) return extra[method](args);
    if (method === 'cleanupCodeRootSetup') return { ...settings, chosen: true, manual: args.paths.map(path => ({ path, state: 'available', reason: '' })) };
    assert.equal(method, 'cleanupScan'); return { entries: [], scanning: false, generation: 1 };
  });
  return { p, calls };
}

test('first launch asks for code folders before scanning and scans only what was chosen', async () => {
  const { p, calls } = firstRunPage({ chosen: false, automatic: ['/work/a', '/work/b'], manual: [], warnings: [] });
  await p.start(); await tick();
  assert.deepEqual(calls.map(c => c[0]), ['cleanupCodeRoots', 'cleanupCached'], 'no scan before the choice');
  assert.equal(p.state.sheet, null);
  assert.equal(p.element('rootInvite').hidden, false);
  p.element('rootInviteChoose').click();
  assert.equal(p.state.sheet, 'roots');
  assert.equal(p.element('sheetClose').hidden, false);
  const body = p.element('sheetBody').innerHTML;
  assert.match(body, /data-root-pick="\/work\/a"[^>]* checked/); assert.match(body, /data-root-pick="\/work\/b"[^>]* checked/);
  p.events.keydown({ key: 'Escape' });
  assert.equal(p.state.sheet, null, 'dismissing the invitation never authorizes scanning');
  assert.equal(calls.length, 2);
  p.element('rootInviteChoose').click();
  p.events.change({ target: { dataset: { rootPick: '/work/b' }, checked: false } });
  assert.equal(p.element('rootPickConfirm').textContent, '扫描这 1 个目录');
  clickOn(p, '[data-root-pick-confirm]'); await tick();
  assert.deepEqual(calls.slice(2), [['cleanupCodeRootSetup', { paths: ['/work/a'] }], ['cleanupScan', {}]]);
  assert.equal(p.state.sheet, null);
  assert.equal(p.element('appMain').inert, false);
});

test('first launch allows choosing no code folders and adding folders from the picker', async () => {
  const { p, calls } = firstRunPage({ chosen: false, automatic: ['/work/a'], manual: [], warnings: [] },
    { cleanupCodeRootPick: () => ({ paths: ['/elsewhere/c'] }) });
  await p.start(); await tick();
  p.element('rootInviteChoose').click();
  assert.equal(p.element('appMain').inert, true, 'the page behind the picker is inert');
  clickOn(p, '[data-root-pick-add]'); await tick();
  assert.match(p.element('sheetBody').innerHTML, /data-root-pick="\/elsewhere\/c"[^>]* checked/);
  for (const path of ['/work/a', '/elsewhere/c']) p.events.change({ target: { dataset: { rootPick: path }, checked: false } });
  assert.equal(p.element('rootPickConfirm').textContent, '不扫代码目录，继续');
  clickOn(p, '[data-root-pick-confirm]'); await tick();
  assert.deepEqual(calls.filter(c => c[0] === 'cleanupCodeRootSetup'), [['cleanupCodeRootSetup', { paths: [] }]]);
  assert.equal(calls.at(-1)[0], 'cleanupScan');
});

test('a saved choice scans right away; reopening from settings starts from the current scope and can be closed', async () => {
  const { p, calls } = firstRunPage({ chosen: true, automatic: ['/work/a', '/work/b'], manual: [{ path: '/work/a', state: 'available', reason: '' }], warnings: [] });
  await p.start(); await tick();
  assert.deepEqual(calls.map(c => c[0]), ['cleanupCodeRoots', 'cleanupCached', 'cleanupScan']);
  assert.equal(p.state.sheet, null);
  assert.match(p.element('codeRootScope').textContent, /只扫描下面列出的目录/);
  p.openRootPicker(false);
  const body = p.element('sheetBody').innerHTML;
  assert.match(body, /data-root-pick="\/work\/a"[^>]* checked/); assert.doesNotMatch(body, /data-root-pick="\/work\/b"[^>]* checked/);
  assert.equal(p.element('sheetClose').hidden, false);
  p.closeSheet();
  assert.equal(p.state.sheet, null);
  assert.equal(calls.filter(c => c[0] === 'cleanupCodeRootSetup').length, 0, 'closing without confirming changes nothing');
});

test('a failed choice keeps the picker open with the reason', async () => {
  const { p, calls } = firstRunPage({ chosen: false, automatic: ['/work/a'], manual: [], warnings: [] },
    { cleanupCodeRootSetup: () => { throw new Error('无法读取此目录'); } });
  await p.start(); await tick();
  p.element('rootInviteChoose').click();
  clickOn(p, '[data-root-pick-confirm]'); await tick();
  assert.equal(p.state.sheet, 'roots');
  assert.match(p.element('sheetBody').innerHTML, /无法读取此目录/);
  assert.equal(calls.some(c => c[0] === 'cleanupScan'), false);
});

test('unavailable manual roots stay unchecked when also returned by discovery', async () => {
  const {p,calls} = firstRunPage({chosen:false, automatic:['/work/live','/work/offline'],
    manual:[{path:'/work/offline',state:'unavailable',reason:'volume disconnected'}], warnings:[]});
  await p.start();
  p.element('rootInviteChoose').click();
  assert.deepEqual([...p.state.rootPick.checked], ['/work/live']);
  clickOn(p,'[data-root-pick-confirm]'); await tick();
  assert.deepEqual(calls.find(([name])=>name==='cleanupCodeRootSetup')[1],{paths:['/work/live']});
});
