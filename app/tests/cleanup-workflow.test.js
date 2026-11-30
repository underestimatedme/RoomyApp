const test = require('node:test');
const assert = require('node:assert/strict');
const core = require('../web/cleanup-core.js');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
// Real page handlers with only DOM and native I/O replaced (same approach as cleanup-page.test.js).
function page(nativeCall) {
  const elements = new Map(), events = {}, questions = [];
  const element = id => {
    if (!elements.has(id)) elements.set(id, { textContent: '', innerHTML: '', hidden: false, disabled: false, className: '', style: {},
      dataset: {}, value: '', setAttribute() {}, focus() {}, addEventListener(name, handler) { this[name] = handler; } });
    return elements.get(id);
  };
  const document = { getElementById: element, documentElement: { dataset: {} }, querySelectorAll: () => [], activeElement: null,
    addEventListener: (name, handler) => { events[name] = handler; } };
  const context = vm.createContext({ document, CleanupCore: core, TilesCore: require('../web/tiles-core.js'), RoomyCore: require('../web/roomy-core.js'),
    HomeUI: require('../web/home-ui.js'), window: { native: { available: true } },
    native: { call: nativeCall }, confirm: q => { questions.push(q); return true; }, alert: x => assert.fail(x), location: { hash: '' }, setTimeout() { return 0; }, clearTimeout() {} });
  const html = fs.readFileSync(path.join(__dirname, '../web/index.html'), 'utf8');
  const script = html.match(/<script>\s*([\s\S]*?)<\/script>/)[1].replace('  start();', '  globalThis.view = { state, render };');
  vm.runInContext(script, context);
  return { ...context.view, element, events, questions, setActive: el => { document.activeElement = el; } };
}
const clickOn = (p, selector) => p.events.click({ target: { closest: s => s === selector ? { dataset: {} } : null } });
const tick = () => new Promise(r => setImmediate(r));

test('选中含 C 档项时点"腾出"先出确认面板，勾齐后才调用 cleanupRun', async () => {
  const calls = [];
  const p = page(async (method, args) => {
    calls.push(method);
    if (method === 'cleanupRun') {
      assert.deepEqual(JSON.parse(JSON.stringify(args)), { ids: ['a', 'c'] });
      return { outcomes: [], freed: 0, trashed: 0, permanent: 7 };
    }
    if (method === 'cleanupScan') return { entries: [], categories: [], generation: 2, scanning: false };
    assert.fail(method);
  });
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'a', title: '旧缓存', size: 5, tier: 'obsolete', selectable: true, reversible: false },
    { id: 'c', title: 'node:<14>', size: 2, tier: 'review', selectable: true, reversible: false }],
    checked: new Set(['a', 'c']) });
  p.render();
  await p.element('homeRun').click();
  assert.deepEqual(calls, [], 'opening the sheet must not run cleanup');
  assert.deepEqual(p.questions, [], 'no browser confirm()');
  assert.equal(p.element('sheet').hidden, false);
  const html = p.element('sheetBody').innerHTML;
  assert.match(html, /移到废纸篓：0 B（可找回）/);
  assert.match(html, /永久删除：7 B（找不回）/);
  assert.match(html, /以下为确认后清的项目，请逐项勾选/);
  assert.match(html, /node:&lt;14&gt;/);
  assert.match(html, /我知道找不回/);
  assert.equal(p.element('confirmRun').disabled, true);
  // Confirming early (e.g. a forged click) is still refused.
  clickOn(p, '[data-confirm-run]'); await tick();
  assert.deepEqual(calls, []);
  p.events.change({ target: { dataset: { ack: 'c' }, checked: true } });
  assert.equal(p.element('confirmRun').disabled, true, 'permanent ack still missing');
  p.events.change({ target: { dataset: { ack: 'c:permanent' }, checked: true } });
  assert.equal(p.element('confirmRun').disabled, false);
  clickOn(p, '[data-confirm-run]'); await tick(); await tick();
  assert.deepEqual(calls, ['cleanupRun', 'cleanupScan']);
  assert.equal(p.element('sheet').hidden, true);
});

test('没有 C 档项时确认面板直接可确认，且可撤回的项不显示永久删除行', async () => {
  const calls = [];
  const p = page(async (method) => { calls.push(method);
    return method === 'cleanupRun' ? { outcomes: [], freed: 0, trashed: 10, permanent: 0 } : { entries: [], categories: [], generation: 2, scanning: false }; });
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'a', title: '缓存', size: 10, tier: 'rebuildable', selectable: true, reversible: true }], checked: new Set(['a']) });
  await p.element('homeRun').click();
  const html = p.element('sheetBody').innerHTML;
  assert.match(html, /移到废纸篓：10 B（可找回）/);
  assert.doesNotMatch(html, /永久删除/);
  assert.equal(p.element('confirmRun').disabled, false);
  clickOn(p, '[data-confirm-run]'); await tick();
  assert.equal(calls[0], 'cleanupRun');
});

test('勾选逐项确认只更新按钮，不重写面板正文，焦点留在原复选框；打开时焦点进入面板', async () => {
  const p = page(async () => assert.fail('no native call'));
  let writes = 0, focused = 0;
  const body = p.element('sheetBody');
  let html = '';
  Object.defineProperty(body, 'innerHTML', { get: () => html, set: v => { writes++; html = v; } });
  p.element('sheetPanel').focus = () => { focused++; };
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'c', title: 'node:14', size: 2, tier: 'review', selectable: true, reversible: false }], checked: new Set(['c']) });
  await p.element('homeRun').click();
  assert.equal(focused, 1, 'focus moves into the sheet when it opens');
  const before = writes;
  p.events.change({ target: { dataset: { ack: 'c' }, checked: true } });
  p.events.change({ target: { dataset: { ack: 'c:permanent' }, checked: true } });
  assert.equal(writes, before, 'toggling an ack must not rewrite (and so destroy) the focused checkbox');
  assert.equal(p.element('confirmRun').disabled, false);
  p.events.change({ target: { dataset: { ack: 'c' }, checked: false } });
  assert.equal(p.element('confirmRun').disabled, true);
});

test('重绘面板时把焦点还给同一个逐项确认复选框', async () => {
  const p = page(async () => assert.fail('no native call'));
  const box = { focus() { this.focused = true; } };
  const body = p.element('sheetBody');
  let html = '';
  Object.defineProperty(body, 'innerHTML', { get: () => html, set: v => { html = v; } });
  body.querySelector = sel => sel === '[data-ack="c"]' ? box : null;
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'c', title: 'x', size: 2, tier: 'review', selectable: true, reversible: true }], checked: new Set(['c']) });
  await p.element('homeRun').click();
  p.setActive({ dataset: { ack: 'c' } });
  p.render();
  assert.equal(box.focused, true);
});

test('取消选中又重新选中的 C 档项要重新勾选；取消和 Escape 清空确认', async () => {
  const p = page(async () => assert.fail('no native call'));
  Object.assign(p.state, { scanning: false, entries: [
    { id: 'c', title: 'x', size: 2, tier: 'review', selectable: true, reversible: true },
    { id: 'a', title: 'y', size: 1, tier: 'rebuildable', selectable: true, reversible: true }], checked: new Set(['a', 'c']) });
  await p.element('homeRun').click();
  p.events.change({ target: { dataset: { ack: 'c' }, checked: true } });
  assert.equal(p.element('confirmRun').disabled, false);
  p.state.checked.delete('c'); p.render();
  assert.equal(p.state.acks.has('c'), false, 'ack for a deselected item is pruned');
  p.state.checked.add('c'); p.render();
  assert.equal(p.element('confirmRun').disabled, true, 'reselected item must be ticked again');
  assert.match(p.element('sheetBody').innerHTML, /data-ack="c"(?![^>]*checked)/);
  p.events.change({ target: { dataset: { ack: 'c' }, checked: true } });
  p.events.keydown({ key: 'Escape' });
  assert.equal(p.state.sheet, null);
  assert.equal(p.state.acks.size, 0);
  await p.element('homeRun').click();
  p.events.click({ target: { closest: s => s === '[data-close]' ? { dataset: {} } : null } });
  assert.equal(p.state.sheet, null);
  assert.equal(p.state.acks.size, 0);
});
