const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const CleanupCore = require('../web/cleanup-core.js');
const TilesCore = require('../web/tiles-core.js');
const RoomyCore = require('../web/roomy-core.js');
const HomeUI = require('../web/home-ui.js');
const MaintenanceUI = require('../web/maintenance-ui.js');

const HTML = fs.readFileSync(path.join(__dirname, '../web/index.html'), 'utf8');
const strip = html => String(html || '').replace(/<[^>]*>/g, ' ').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');

// The real page script and the real HomeUI, with only DOM and native I/O replaced (same approach as cleanup-page.test.js).
const memoryStorage = (seed = {}) => { const data = new Map(Object.entries(seed)); return { data, getItem: k => (data.has(k) ? data.get(k) : null), setItem: (k, v) => { data.set(k, String(v)); } }; };
const BLOCKED = Symbol('blocked');   // localStorage 的访问本身就抛错（私密模式、禁用站点数据）
function page(nativeCall = async m => assert.fail(`unexpected native call ${m}`), { storage = memoryStorage(), live = true } = {}) {
  const elements = new Map(), events = {}, listeners = {}, calls = [], timers = [], navigations = [];
  const element = id => {
    if (!elements.has(id)) {
      const attrs = {};
      // 初始 hidden 跟静态标记一致
      const tag = HTML.match(new RegExp(`<[^>]*\\bid="${id}"[^>]*>`));
      elements.set(id, { id, textContent: '', innerHTML: '', hidden: !!tag && /\shidden[\s>=]/.test(tag[0]), disabled: false, className: '', style: {}, dataset: {}, value: '',
        setAttribute(k, v) { attrs[k] = String(v); }, getAttribute: k => attrs[k], attrs, focus() {},
        addEventListener(name, handler) { this[name] = handler; } });
    }
    return elements.get(id);
  };
  const document = { getElementById: element, documentElement: { dataset: {} }, querySelectorAll: () => [], activeElement: null,
    addEventListener: (name, handler) => { events[name] = handler; } };
  const native = { call: async (method, args) => { calls.push([method, JSON.parse(JSON.stringify(args || {}))]); return nativeCall(method, args); },
    on: (name, fn) => { listeners[name] = fn; } };
  const sandbox = { document, CleanupCore, TilesCore, RoomyCore, HomeUI, MaintenanceUI, window: { native: { available: live } },
    native, confirm: () => true, alert: x => assert.fail(x), location: { hash: '', assign: url => navigations.push(url) },
    // 自动隐藏的状态靠定时器：测试里只记下来，由测试决定什么时候触发
    setTimeout: (fn, ms) => { timers.push({ fn, ms, cleared: false }); return timers.length; }, clearTimeout: id => { if (timers[id - 1]) timers[id - 1].cleared = true; } };
  if (storage === BLOCKED) Object.defineProperty(sandbox, 'localStorage', { get() { throw new Error('denied'); } });
  else sandbox.localStorage = storage;
  const context = vm.createContext(sandbox);
  const script = HTML.match(/<script>\s*([\s\S]*?)<\/script>/)[1]
    .replace('  start();', '  globalThis.view = { state, apply, render, home, scan, acceptStage, acceptReport };');
  vm.runInContext(script, context);
  return { ...context.view, element, events, listeners, calls, timers, navigations, document, html: HTML, storage };
}

let generation = 0;
const payloadWith = entries => ({ entries, generation: ++generation, scanning: false, disk: { total: 500e9, free: 20e9 } });
const ent = (id, tier, size, extra = {}) => ({ id, title: id, path: `/x/${id}`, size, tier, selectable: tier !== 'locked',
  reversible: true, defaultChecked: tier === 'obsolete', ...extra });
const tick = async (n = 3) => { for (let i = 0; i < n; i++) await new Promise(r => setImmediate(r)); };
const ev = (selector, dataset) => ({ target: { closest: s => s === selector ? { dataset } : null }, preventDefault() { this.prevented = true; }, clientX: 20, clientY: 20 });
const tileEv = id => ev('[data-tile]', { tile: id });
const tileIds = p => [...p.element('homeTiles').innerHTML.matchAll(/data-tile="([^"]+)"/g)].map(m => m[1]);
const reEsc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const tileHtml = (p, id) => {
  const m = p.element('homeTiles').innerHTML.match(new RegExp(`<button[^>]*data-tile="${reEsc(id)}"[^>]*>[\\s\\S]*?</button>`));
  assert.ok(m, `tile ${id} rendered`);
  return m[0];
};
const clickTile = (p, id) => p.element('homeTiles').click(tileEv(id));

test('the headline separates safe cleanup from items requiring selection', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'obsolete', 3e9, { group: 'Valley 的 worktree' }), ent('a2', 'obsolete', 2e9, { group: 'Valley 的 worktree' }),
    ent('npm', 'rebuildable', 2e9), ent('model', 'review', 4e9, { reversible: false }),
    ent('cfg', 'locked', 1e9, { lockReason: '登录态与设置，删了要重新登录' })]));
  assert.doesNotMatch(p.html, /腾空间/);
  assert.match(p.element('homeAvailable').textContent, /^5\.0 GB$/, 'only the safe tier counts as sure');
  assert.equal(p.element('homeMore').textContent, '(+ 可选清理 6.0 GB)');
  assert.equal(p.element('homeMore').hidden, false);
  assert.match(p.html, /class="home-available-label">可放心清理</);
  assert.match(p.element('homeRun').textContent, /^5\.0 GB$/);
  p.apply(payloadWith([ent('only', 'obsolete', 1e9)]));
  assert.equal(p.element('homeMore').hidden, true, 'nothing extra: the gray part disappears');
});

test('clicking an item tile toggles it and updates the run button', () => {
  const p = page();
  p.apply(payloadWith([ent('cache', 'rebuildable', 2e9), ent('other', 'rebuildable', 3e9)]));
  assert.equal(p.element('homeRun').textContent, '0 B');
  clickTile(p, 'item:cache');
  assert.deepEqual([...p.state.checked], ['cache']);
  assert.equal(p.element('homeRun').textContent, '2.0 GB');
  assert.match(tileHtml(p, 'item:cache'), /s-all/);
  clickTile(p, 'item:cache');
  assert.equal(p.state.checked.size, 0);
  assert.equal(p.element('homeRun').textContent, '0 B');
});

test('clicking a group tile zooms in and back returns', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'rebuildable', 2e9, { group: 'G' }), ent('b', 'rebuildable', 1e9, { group: 'G' }), ent('c', 'obsolete', 5e9)]));
  assert.ok(tileIds(p).includes('group:rebuildable:G'));
  assert.equal(p.element('homeBack').hidden, true);
  clickTile(p, 'group:rebuildable:G');
  assert.equal(p.home.state.zoom.length, 1);
  assert.equal(p.state.checked.has('a'), false, 'zooming in never selects the group');
  assert.deepEqual(tileIds(p).sort(), ['item:a', 'item:b']);
  assert.equal(p.element('homeBack').hidden, false);
  p.element('homeBack').click();
  assert.equal(p.home.state.zoom.length, 0);
  assert.equal(p.element('homeBack').hidden, true);
  assert.ok(tileIds(p).includes('group:rebuildable:G'));
});

test('right-click on a group selects its selectable members', () => {
  const p = page();
  p.apply(payloadWith([ent('r1', 'rebuildable', 2e9, { group: 'G' }), ent('r2', 'rebuildable', 2e9, { group: 'G' }),
    ent('held', 'rebuildable', 2e9, { group: 'G', safetyHold: true })]));
  const e = tileEv('group:rebuildable:G');
  p.element('homeTiles').contextmenu(e);
  assert.equal(e.prevented, true);
  assert.deepEqual([...p.state.checked].sort(), ['r1', 'r2']);
  assert.equal(p.home.state.zoom.length, 0, 'right-click selects without zooming');
  p.element('homeTiles').contextmenu(tileEv('group:rebuildable:G'));
  assert.equal(p.state.checked.size, 0, 'a fully selected group is cleared by a second right-click');
});

test('a partially selected group shows a middle state and its selected size', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'rebuildable', 2e9, { group: 'G' }), ent('b', 'rebuildable', 1e9, { group: 'G' })]));
  clickTile(p, 'group:rebuildable:G');
  clickTile(p, 'item:a');
  p.element('homeBack').click();
  const html = tileHtml(p, 'group:rebuildable:G');
  assert.match(html, /s-some/);
  assert.match(strip(html), /⤓ 2\.0 GB/);
});

test('select-all icon appears only when zoomed into a group and toggles the group', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'review', 2e9, { group: 'G' }), ent('b', 'review', 1e9, { group: 'G' }),
    ent('h', 'review', 1e9, { group: 'G', safetyHold: true })]));
  assert.equal(p.element('homeSelectAll').hidden, true);
  clickTile(p, 'group:review:G');
  assert.equal(p.element('homeSelectAll').hidden, false);
  p.element('homeSelectAll').click();
  assert.deepEqual([...p.state.checked].sort(), ['a', 'b'], 'held member is skipped');
  assert.equal(p.element('homeSelectAll').getAttribute('aria-pressed'), 'true');
  p.element('homeSelectAll').click();
  assert.equal(p.state.checked.size, 0);
  p.element('homeBack').click();
  assert.equal(p.element('homeSelectAll').hidden, true);
});

const folderNodes = {
  '/': { nodes: [
    { path: '/Users/me', name: 'me', size: 60e9, tier: null, entryID: null, selectable: false, hasChildren: true, unreadable: false },
    { path: '/Users/me/Library/Mail', name: 'Mail', size: 8e9, tier: null, entryID: null, selectable: false, hasChildren: false, unreadable: true },
    { path: '/…', name: '其余', size: 3e9, tier: null, entryID: null, selectable: false, hasChildren: false, unreadable: false },
  ], total: 71e9, parent: null },
  '/Users/me': { nodes: [
    { path: '/Users/me/cache', name: 'cache', size: 20e9, tier: 'obsolete', entryID: 'e1', selectable: true, hasChildren: true, unreadable: false },
    { path: '/Users/me/cfg', name: 'cfg', size: 10e9, tier: 'locked', entryID: 'lk', selectable: true, hasChildren: false, unreadable: false },
    { path: '/Users/me/docs', name: 'docs', size: 15e9, tier: null, entryID: null, selectable: false, hasChildren: false, unreadable: false },
  ], total: 60e9, parent: '/' },
};
const folderNative = (pending = false) => async (method, args) => {
  if (method === 'cleanupFolders') return pending ? { pending: true } : folderNodes[args.path];
  if (method === 'maintenancePrivacySettings') return {};
  assert.fail(method);
};
const folderEntries = () => [ent('e1', 'obsolete', 20e9, { path: '/Users/me/cache', defaultChecked: false }),
  ent('lk', 'locked', 10e9, { path: '/Users/me/cfg' })];

test('unreadable folder tile opens the permission guide', async () => {
  const p = page(folderNative());
  p.apply(payloadWith(folderEntries()));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  assert.deepEqual(p.calls[0], ['cleanupFolders', { path: '/' }]);
  assert.equal(p.home.state.arrange, 'folder');
  assert.equal(p.element('homeAlert').hidden, true);
  clickTile(p, 'unreadable:/Users/me/Library/Mail');
  assert.equal(p.element('homeAlert').hidden, false);
  assert.match(p.element('homeAlert').innerHTML, /完全磁盘访问权限/);
  assert.equal(p.state.checked.size, 0);
  p.element('homeAlert').click(ev('[data-open-privacy]', {}));
  await tick();
  assert.ok(p.calls.some(c => c[0] === 'maintenancePrivacySettings'));
});

test('folder tiles drill in by path, entry tiles select, grey folders and the rest are inert', async () => {
  const p = page(folderNative());
  p.apply(payloadWith(folderEntries()));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  clickTile(p, 'rest:/…');
  assert.equal(p.calls.length, 1, 'the rest tile is inert');
  clickTile(p, 'folder:/Users/me');
  await tick();
  assert.deepEqual(p.home.state.zoom, ['/Users/me']);
  assert.deepEqual(p.calls.at(-1), ['cleanupFolders', { path: '/Users/me' }]);
  assert.match(tileHtml(p, 'item:e1'), /c-obsolete/);
  clickTile(p, 'item:e1');
  assert.deepEqual([...p.state.checked], ['e1']);
  assert.equal(p.home.state.zoom.length, 1, 'an entry tile is selected, never drilled into');
  clickTile(p, 'item:lk');
  clickTile(p, 'folder:/Users/me/docs');
  await tick();
  assert.deepEqual([...p.state.checked], ['e1'], 'a locked entry stays unselectable even if native says selectable');
  assert.deepEqual(p.home.state.zoom, ['/Users/me'], 'a folder without children does not drill');
  p.element('homeBack').click();
  await tick();
  assert.deepEqual(p.home.state.zoom, []);
  assert.deepEqual(p.calls.at(-1), ['cleanupFolders', { path: '/' }]);
});

test('a pending folder walk is fetched again when it becomes ready', async () => {
  let pending = true;
  const p = page(async (method, args) => (pending ? { pending: true } : folderNodes[args.path]));
  p.apply(payloadWith(folderEntries()));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  assert.deepEqual(tileIds(p), []);
  assert.match(p.element('homeTiles').innerHTML, /home-pending/);
  pending = false;
  p.listeners.cleanupFoldersReady({ generation: 1 });
  await tick();
  assert.ok(tileIds(p).includes('folder:/Users/me'));
  // 新清单到达：数字立刻更新，旧的方块留着直到新的一层取回来
  p.apply(payloadWith([...folderEntries(), ent('fresh', 'obsolete', 5e9)]));
  assert.equal(p.element('homeRun').textContent, '5.0 GB');
  assert.ok(tileIds(p).includes('folder:/Users/me'));
  await tick();
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'tier' }));
  assert.deepEqual(p.home.state.zoom, []);
  assert.ok(tileIds(p).includes('item:e1'));
});

test('grey and locked tiles ignore clicks', () => {
  const p = page();
  p.apply(payloadWith([ent('lock', 'locked', 3e9, { lockReason: '正在使用' }),
    ent('prot', 'rebuildable', 2e9, { selectable: false, userProtected: true }),
    ent('g1', 'locked', 2e9, { group: 'L' }), ent('g2', 'locked', 2e9, { group: 'L' }), ent('ok', 'rebuildable', 1e9)]));
  for (const id of ['item:lock', 'item:prot', 'group:locked:L']) {
    clickTile(p, id);
    p.element('homeTiles').contextmenu(tileEv(id));
  }
  assert.equal(p.state.checked.size, 0);
  assert.equal(p.state.touched.size, 0);
  assert.equal(p.home.state.zoom.length, 0);
  assert.match(tileHtml(p, 'item:lock'), /c-locked/);
});

test('default selection is the safe tier only', () => {
  const p = page();
  p.apply(payloadWith([ent('safe', 'obsolete', 3e9), ent('opt', 'rebuildable', 2e9), ent('rev', 'review', 4e9),
    ent('lock', 'locked', 1e9)]));
  assert.deepEqual([...p.state.checked], ['safe']);
  assert.equal(p.element('homeRun').textContent, '3.0 GB');
  assert.equal(p.element('homeRun').disabled, false);
});

test('rescanKeepsManualSelection', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'obsolete', 3e9), ent('b', 'obsolete', 2e9), ent('r', 'rebuildable', 2e9)]));
  clickTile(p, 'item:a');
  clickTile(p, 'item:r');
  assert.deepEqual([...p.state.checked].sort(), ['b', 'r']);
  p.apply(payloadWith([ent('a', 'obsolete', 3e9), ent('b', 'obsolete', 2e9), ent('r', 'rebuildable', 2e9), ent('c', 'obsolete', 1e9)]));
  assert.deepEqual([...p.state.checked].sort(), ['b', 'c', 'r']);
});

test('run opens the existing confirmation sheet with trash and permanent lines', async () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'obsolete', 3e9), ent('b', 'obsolete', 1e9, { reversible: false }), ent('c', 'review', 2e9, { reversible: false })]));
  clickTile(p, 'item:c');
  await p.element('homeRun').click();
  assert.deepEqual(p.calls, [], 'opening the sheet runs nothing');
  assert.equal(p.state.sheet, 'confirm');
  assert.equal(p.element('sheet').hidden, false);
  const body = p.element('sheetBody').innerHTML;
  assert.match(body, /移到废纸篓：3\.0 GB（可找回）/);
  assert.match(body, /永久删除：3\.0 GB（找不回）/);
  assert.match(body, /data-ack="c"/);
  assert.match(body, /我知道找不回/);
  assert.equal(p.element('confirmRun').disabled, true);
});

test('run is disabled while nothing is selected or the list is from the cache', () => {
  const p = page();
  p.apply(payloadWith([ent('opt', 'rebuildable', 2e9)]));
  assert.equal(p.element('homeRun').disabled, true);
  p.apply({ ...payloadWith([ent('safe', 'obsolete', 3e9)]), fromCache: true });
  assert.equal(p.element('homeRun').disabled, true);
  clickTile(p, 'item:safe');
  assert.deepEqual([...p.state.checked], ['safe'], 'the cached list cannot be changed');
});

test('tiles carry a tier icon and an aria-label', () => {
  const p = page();
  p.apply(payloadWith([ent('old', 'obsolete', 4e9), ent('npm', 'rebuildable', 3e9), ent('model', 'review', 2e9),
    ent('cfg', 'locked', 1e9), ent('h1', 'rebuildable', 1e9, { group: 'Hub' }), ent('h2', 'rebuildable', 1e9, { group: 'Hub' })]));
  const expected = { 'item:old': ['old 4.0 GB 放心清', /✓/], 'item:npm': ['npm 3.0 GB 可选清', /＋/],
    'item:model': ['model 2.0 GB 确认后清', /！/], 'item:cfg': ['cfg 1.0 GB 不能删', /class="lock"/],
    'group:rebuildable:Hub': ['Hub 2.0 GB 可选清', /＋/] };
  for (const [id, [label, icon]] of Object.entries(expected)) {
    const html = tileHtml(p, id);
    assert.match(html, /^<button type="button"/);
    assert.match(html, new RegExp(`aria-label="${reEsc(label)}"`));
    assert.match(html, icon);
  }
});

test('hover tip shows name, size, tier and the escaped lock reason', () => {
  const p = page();
  p.apply(payloadWith([ent('busy', 'locked', 2e9, { title: 'Busy', lockReason: '被 <b>Xcode</b> 占用' }), ent('ok', 'obsolete', 2e9)]));
  assert.equal(p.element('tileTip').hidden, true);
  p.element('homeTiles').mouseover(tileEv('item:busy'));
  const tip = p.element('tileTip');
  assert.equal(tip.hidden, false);
  assert.match(tip.innerHTML, /Busy/);
  assert.match(tip.innerHTML, /2\.0 GB/);
  assert.match(tip.innerHTML, /不能删/);
  assert.match(tip.innerHTML, /被 &lt;b&gt;Xcode&lt;\/b&gt; 占用/);
  p.element('homeTiles').mouseleave({});
  assert.equal(tip.hidden, true);
});

test('keyboard focus stays on the tile that was toggled after the tiles are redrawn', () => {
  const p = page();
  p.apply(payloadWith([ent('cache', 'rebuildable', 2e9), ent('other', 'rebuildable', 3e9)]));
  const focused = [];
  p.element('homeTiles').querySelector = sel => ({ focus() { focused.push(sel); } });
  p.document.activeElement = { dataset: { tile: 'item:cache' } };
  clickTile(p, 'item:cache');
  assert.deepEqual([...p.state.checked], ['cache']);
  assert.equal(focused.at(-1), '[data-tile="item:cache"]');
});

test('folder entry tiles take the tier of the live list: missing, protected and locked entries draw grey', async () => {
  const nodes = { nodes: [
    { path: '/r/prot', name: 'prot', size: 30e9, tier: 'obsolete', entryID: 'prot', selectable: true, hasChildren: false, unreadable: false },
    { path: '/r/gone', name: 'gone', size: 20e9, tier: 'rebuildable', entryID: 'gone', selectable: true, hasChildren: false, unreadable: false },
    { path: '/r/moved', name: 'moved', size: 15e9, tier: 'obsolete', entryID: 'moved', selectable: true, hasChildren: false, unreadable: false },
    { path: '/r/ok', name: 'ok', size: 10e9, tier: 'obsolete', entryID: 'ok', selectable: true, hasChildren: false, unreadable: false },
  ], total: 75e9, parent: null };
  const p = page(async () => nodes);
  p.apply(payloadWith([ent('prot', 'obsolete', 30e9, { userProtected: true, selectable: false }),
    ent('moved', 'locked', 15e9), ent('ok', 'rebuildable', 10e9)]));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  for (const id of ['item:prot', 'item:gone', 'item:moved']) {
    assert.match(tileHtml(p, id), /c-locked/, id);
    assert.match(tileHtml(p, id), /不能删/, id);
    clickTile(p, id);
  }
  assert.equal(p.state.checked.size, 0);
  assert.match(tileHtml(p, 'item:ok'), /c-rebuildable/, 'the live tier wins over the walk snapshot');
});

test('a folder response that arrives after going back is dropped and the root layer stays', async () => {
  const pending = [];
  const p = page((method, args) => new Promise(resolve => pending.push({ path: args.path, resolve })));
  p.apply(payloadWith(folderEntries()));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  pending.shift().resolve(folderNodes['/']);
  await tick();
  clickTile(p, 'folder:/Users/me');
  p.element('homeBack').click();
  assert.deepEqual(pending.map(x => x.path), ['/Users/me', '/']);
  const [inner, root] = pending;
  root.resolve(folderNodes['/']);
  await tick();
  inner.resolve(folderNodes['/Users/me']);
  await tick();
  assert.deepEqual(p.home.state.zoom, []);
  assert.ok(tileIds(p).includes('folder:/Users/me'));
  assert.ok(!tileIds(p).includes('item:e1'), 'the late inner layer never replaces the root');
});

// ---- 非正常状态：扫描中、缓存、出错/缺权限、空 ----
const deferred = () => { let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; };
const shown = (p, id) => p.element(id).hidden === false;
const word = p => p.element('homeStatusWord').textContent;
// The status indicator stays concise while details remain available elsewhere.
const assertQuiet = p => {
  assert.ok([...word(p)].length <= 6, `status word "${word(p)}"`);
  assert.doesNotMatch(word(p), /[。，；：]/);
};
const stage = (generation, name, state, seconds = 0) => ({ generation, stage: name, state, seconds });

test('scanning shows a progress ring with a stage icon, disables run, and can be cancelled', async () => {
  const scan = deferred();
  const p = page(async method => method === 'cleanupScan' ? scan.promise : method === 'cleanupCancel' ? { cancelled: true } : assert.fail(method));
  const running = p.scan();
  assert.equal(shown(p, 'homeScan'), true);
  assert.match(p.element('homeScanRing').innerHTML, /data-stage="discover"/);
  assert.match(p.element('homeScanRing').innerHTML, /ring-arc/);
  assert.equal(p.element('homeRun').disabled, true);
  p.acceptStage(stage(1, 'discover', 'done', 3));
  p.acceptStage(stage(1, 'measure', 'running'));
  assert.match(p.element('homeScanRing').innerHTML, /data-stage="measure"/);
  assert.equal(word(p), '统计');
  assert.match(p.element('homeScan').title, /统计大小/);
  assertQuiet(p);
  assert.equal(shown(p, 'homeEmpty'), false, 'a scan in progress is not an empty list');

  p.element('homeCancel').click();
  assert.deepEqual(p.calls.map(c => c[0]), ['cleanupScan', 'cleanupCancel']);
  assert.equal(p.state.scanning, false);
  assert.equal(shown(p, 'homeScan'), false);
  // 取消的那次扫描晚到的结果不再生效
  scan.resolve(payloadWith([ent('late', 'obsolete', 3e9)]));
  await running;
  assert.equal(p.state.entries.length, 0);
  assert.equal(shown(p, 'homeRefresh'), true, 'a cancelled scan leaves a way to run it again');
  assert.equal(word(p), '已取消');
  assert.match(p.element('homeTiles').className, /\bdim\b/);
  assert.equal(p.element('homeRefresh').disabled, false);
  assert.equal(p.element('homeRun').disabled, true);
});

test('the scan says what it is doing and, after one full scan, roughly how long is left', async () => {
  const storage = memoryStorage();
  const first = deferred();
  const p = page(async method => (method === 'cleanupScan' ? first.promise : assert.fail(method)), { storage });
  const running = p.scan();
  p.acceptStage(stage(1, 'discover', 'running'));
  assert.match(p.element('homeScanText').textContent, /^查找缓存、构建产物和 worktree · 已用 \d+ 秒$/, 'no history yet: only the time so far');
  p.acceptStage(stage(1, 'discover', 'done', 9));
  p.acceptStage(stage(1, 'measure', 'running'));
  assert.match(p.element('homeScanText').textContent, /^统计每一项占多大 · /);
  p.acceptStage(stage(1, 'measure', 'done', 10));
  p.acceptStage(stage(1, 'assemble', 'running'));
  assert.match(p.element('homeScanText').textContent, /^核对哪些能放心删 · /);
  p.acceptStage(stage(1, 'assemble', 'done', 7));
  assert.match(p.element('homeScanText').textContent, /^整理清单 · /);
  assert.ok(p.timers.some(t => t.ms === 1000 && !t.cleared), 'the text refreshes every second');
  assertQuiet(p);
  first.resolve(payloadWith([ent('a', 'obsolete', 1e9)]));
  await running;
  assert.equal(p.element('homeScanText').textContent, '');
  const times = JSON.parse(storage.data.get('roomy.scanTimes'));
  assert.deepEqual([times.discover, times.measure, times.assemble], [9, 10, 7]);
  assert.ok(times.tail >= 0 && times.tail < 5);

  // 第二次扫描：用上次的耗时估计剩余（约 26 秒，按 5 秒取整）
  const second = deferred();
  const q = page(async method => (method === 'cleanupScan' ? second.promise : assert.fail(method)), { storage });
  const again = q.scan();
  q.acceptStage(stage(1, 'discover', 'running'));
  assert.match(q.element('homeScanText').textContent, /^查找缓存、构建产物和 worktree · 还要约 30 秒$/);
  q.acceptStage(stage(1, 'discover', 'done', 9));
  q.acceptStage(stage(1, 'measure', 'done', 10));
  q.acceptStage(stage(1, 'assemble', 'running'));
  assert.match(q.element('homeScanText').textContent, /· 还要约 (5|10) 秒$/);
  second.resolve(payloadWith([]));
  await again;
});

test('the run buttons carry an icon from the stylesheet and say what they do', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  assert.equal(p.element('homeRun').textContent, '2.0 GB');
  assert.equal(p.element('homeRun').getAttribute('aria-label'), '清理选中项 2.0 GB');
  assert.equal(p.element('homeRunTop').title, '清理选中项 2.0 GB');
  const css = fs.readFileSync(path.join(__dirname, '../web/shell.css'), 'utf8');
  assert.match(css, /\.home-run::before,\.home-run-top::before\{[^}]*mask:url\("data:image\/svg\+xml/);
  assert.doesNotMatch(p.html, /id="homeRun"[^>]*>⤓/);
});

test('cancel does nothing when no scan is running', async () => {
  const p = page(async method => method === 'cleanupScan' ? payloadWith([ent('a', 'obsolete', 1e9)]) : assert.fail(method));
  await p.scan();
  assert.equal(shown(p, 'homeScan'), false);
  p.element('homeCancel').click();
  assert.deepEqual(p.calls.map(c => c[0]), ['cleanupScan']);
});

test('a stage event of an older scan never moves the ring', () => {
  const p = page();
  p.render();
  p.acceptStage(stage(2, 'measure', 'running'));
  p.acceptStage(stage(1, 'assemble', 'running'));
  assert.match(p.element('homeScanRing').innerHTML, /data-stage="measure"/);
});

test('cached results dim the tiles, show a refresh icon and keep run disabled', async () => {
  const p = page(async method => method === 'cleanupScan' ? payloadWith([ent('safe', 'obsolete', 3e9)]) : assert.fail(method));
  const cached = { ...payloadWith([ent('safe', 'obsolete', 3e9)]), fromCache: true, generation: 0, scannedAt: new Date(Date.now() - 5 * 60000).toISOString() };
  p.apply(cached);
  assert.match(p.element('homeTiles').className, /\bdim\b/);
  assert.equal(shown(p, 'homeRefresh'), true);
  assert.match(p.element('homeRefresh').title, /上次扫描于 5 分钟前/);
  assert.equal(p.element('homeRefresh').disabled, true, 'the refresh already under way is not started twice');
  assert.equal(p.element('homeRun').disabled, true);
  assert.equal(word(p), '发现', 'the scan that follows the cache is shown as progress');
  assertQuiet(p);
  // 新结果到了：恢复亮度，刷新图标消失，腾出按钮可用
  await p.scan();
  assert.doesNotMatch(p.element('homeTiles').className, /\bdim\b/);
  assert.equal(shown(p, 'homeRefresh'), true, 'the one rescan control stays in the bar');
  assert.equal(p.element('homeRefresh').disabled, false);
  assert.equal(p.element('homeRun').disabled, false);
});

test('a failed scan after the cache keeps the dimmed list and refresh starts a new scan', async () => {
  let attempts = 0;
  const p = page(async method => {
    assert.equal(method, 'cleanupScan');
    if (++attempts === 1) throw new Error('磁盘读取失败');
    return payloadWith([ent('safe', 'obsolete', 3e9)]);
  });
  p.apply({ ...payloadWith([ent('safe', 'obsolete', 3e9)]), fromCache: true, generation: 0 });
  await p.scan();
  assert.match(p.element('homeTiles').className, /\bdim\b/);
  assert.equal(p.element('homeRefresh').disabled, false);
  assert.equal(word(p), '扫描出错');
  p.element('homeRefresh').click();
  await tick();
  assert.equal(attempts, 2);
  assert.equal(shown(p, 'homeAlertBtn'), false, 'the error clears with the next scan');
  assert.doesNotMatch(p.element('homeTiles').className, /\bdim\b/);
});

test('a scan error becomes a warning icon whose popover gives the reason and the way to the permission', async () => {
  const p = page(async method => {
    if (method === 'maintenancePrivacySettings') return {};
    assert.equal(method, 'cleanupScan');
    throw new Error('读取 <家目录> 失败');
  });
  await p.scan();
  assert.equal(shown(p, 'homeAlertBtn'), true);
  assert.equal(p.element('feedback').hidden, true, 'the error no longer lands in the banner');
  assert.equal(p.element('feedback').textContent, '');
  assert.equal(word(p), '扫描出错');
  assert.equal(shown(p, 'homeEmpty'), false, 'an error is not an empty list');
  assert.equal(p.element('homeAlert').hidden, true);
  assertQuiet(p);
  p.element('homeAlertBtn').click();
  assert.equal(p.element('homeAlert').hidden, false);
  assert.match(p.element('homeAlert').innerHTML, /读取 &lt;家目录&gt; 失败/);
  assert.match(p.element('homeAlert').innerHTML, /data-open-privacy/);
  assert.match(p.element('homeAlert').innerHTML, /完全磁盘访问权限/);
  p.element('homeAlert').click(ev('[data-open-privacy]', {}));
  await tick();
  assert.ok(p.calls.some(c => c[0] === 'maintenancePrivacySettings'));
  assert.equal(p.element('homeAlert').hidden, true);
  p.element('homeAlertBtn').click();
  p.element('homeAlertBtn').click();
  assert.equal(p.element('homeAlert').hidden, true, 'the icon toggles the popover');
});

test('unreadable folders reported by the scan show the permission warning', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'obsolete', 3e9)]));
  assert.equal(shown(p, 'homeAlertBtn'), false);
  p.acceptReport({ generation: p.state.generation, overview: { unreadableHints: ['/Users/me/Library/Mail'], unreadableSystemCount: 2 } });
  assert.equal(shown(p, 'homeAlertBtn'), true);
  assert.equal(word(p), '读不到');
  assertQuiet(p);
  p.element('homeAlertBtn').click();
  assert.match(p.element('homeAlert').innerHTML, /\/Users\/me\/Library\/Mail/);
  assert.match(p.element('homeAlert').innerHTML, /完全磁盘访问权限/);
  assert.match(p.element('homeAlert').innerHTML, /data-open-privacy/);
  // 授权后的新扫描里没有读不到的目录：图标消失，打开着的浮层也收起
  p.apply(payloadWith([ent('a', 'obsolete', 3e9)]));
  p.acceptReport({ generation: p.state.generation, overview: { unreadableHints: [], unreadableSystemCount: 0 } });
  assert.equal(shown(p, 'homeAlertBtn'), false);
  assert.equal(p.element('homeAlert').hidden, true);
});

test('nothing to clean shows the empty icon, and only then', async () => {
  const p = page(async method => assert.fail(method));
  p.apply(payloadWith([]));
  assert.equal(shown(p, 'homeEmpty'), true);
  assert.equal(p.element('homeRun').disabled, true);
  assertQuiet(p);
  p.apply(payloadWith([ent('a', 'obsolete', 3e9)]));
  assert.equal(shown(p, 'homeEmpty'), false);
  p.apply(payloadWith([ent('only', 'locked', 3e9)]));
  assert.equal(shown(p, 'homeEmpty'), false, 'grey tiles are still something to look at');
});

test('folder view: a failed walk shows the warning state and a pending walk shows the ring', async () => {
  const failing = page(async method => { assert.equal(method, 'cleanupFolders'); throw new Error('遍历被中断'); });
  failing.apply(payloadWith(folderEntries()));
  failing.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  assert.equal(shown(failing, 'homeAlertBtn'), true);
  assert.doesNotMatch(failing.element('homeTiles').innerHTML, /home-pending/);
  assert.equal(word(failing), '统计出错');
  assertQuiet(failing);
  failing.element('homeAlertBtn').click();
  assert.match(failing.element('homeAlert').innerHTML, /遍历被中断/);
  // 换回档位视图：文件夹这一层的错误不再挂在图标上
  failing.element('homeArrange').click(ev('[data-arrange]', { arrange: 'tier' }));
  assert.equal(shown(failing, 'homeAlertBtn'), false);

  const pending = page(folderNative(true));
  pending.apply(payloadWith(folderEntries()));
  pending.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  assert.match(pending.element('homeTiles').innerHTML, /home-pending[\s\S]*ring-arc/);
  assert.equal(shown(pending, 'homeAlertBtn'), false);
});

test('the permission guide opened from an unreadable tile still works with the new popover', async () => {
  const p = page(folderNative());
  p.apply(payloadWith(folderEntries()));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  clickTile(p, 'unreadable:/Users/me/Library/Mail');
  assert.match(p.element('homeAlert').innerHTML, /\/Users\/me\/Library\/Mail/);
  assert.match(p.element('homeAlert').innerHTML, /data-open-privacy/);
});

test('a protection-rules error blocks cleanup and is explained in the warning popover, not the banner', () => {
  const p = page();
  p.apply({ ...payloadWith([ent('a', 'obsolete', 3e9)]), protectionError: '保护规则读不了' });
  assert.equal(shown(p, 'homeAlertBtn'), true);
  assert.equal(p.element('feedback').textContent, '');
  assert.ok(p.element('homeRun').disabled);
  assertQuiet(p);
  p.element('homeAlertBtn').click();
  assert.match(p.element('homeAlert').innerHTML, /保护规则读不了/);
});

// ---- Task 6 复核遗留 ----
test('a cancelled scan in folder view shows the idle dimmed state, not an endless ring', async () => {
  const scan = deferred();
  const p = page(async method => method === 'cleanupScan' ? scan.promise : method === 'cleanupCancel' ? { cancelled: true } : { pending: true });
  p.apply(payloadWith(folderEntries()));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  const running = p.scan();
  assert.doesNotMatch(p.element('homeTiles').innerHTML, /home-pending/, 'the scan ring is the only ring while scanning');
  p.element('homeCancel').click();
  await tick();
  scan.resolve(payloadWith([]));
  await running;
  assert.equal(p.state.cancelled, true);
  assert.doesNotMatch(p.element('homeTiles').innerHTML, /home-pending|ring-arc/);
  assert.match(p.element('homeTiles').className, /\bdim\b/);
  assert.equal(shown(p, 'homeRefresh'), true);
});

test('refresh stays disabled until the native cancel call has returned', async () => {
  const cancel = deferred();
  const p = page(async method => method === 'cleanupScan' ? new Promise(() => {}) : method === 'cleanupCancel' ? cancel.promise : assert.fail(method));
  p.scan();
  p.element('homeCancel').click();
  assert.equal(p.state.scanning, false);
  assert.equal(p.element('homeRefresh').disabled, true, 'cancel still in flight');
  p.element('homeRefresh').click();
  assert.deepEqual(p.calls.map(c => c[0]), ['cleanupScan', 'cleanupCancel'], 'no new scan can overtake the cancel');
  cancel.resolve({ cancelled: true });
  await tick();
  assert.equal(p.element('homeRefresh').disabled, false);
  p.element('homeRefresh').click();
  assert.deepEqual(p.calls.map(c => c[0]), ['cleanupScan', 'cleanupCancel', 'cleanupScan']);
});

test('the permission shortcut is offered for missing-permission and generic scan errors only', async () => {
  const open = async err => {
    const p = page(async () => { throw new Error(err); });
    await p.scan();
    p.element('homeAlertBtn').click();
    return p.element('homeAlert').innerHTML;
  };
  assert.match(await open('读取家目录失败'), /data-open-privacy/);
  const license = await open('试用已结束');
  assert.match(license, /试用已结束/);
  assert.doesNotMatch(license, /data-open-privacy|完全磁盘访问权限/);
  const protection = page();
  protection.apply({ ...payloadWith([ent('a', 'obsolete', 3e9)]), protectionError: '保护规则读不了' });
  protection.element('homeAlertBtn').click();
  assert.match(protection.element('homeAlert').innerHTML, /保护规则读不了/);
  assert.doesNotMatch(protection.element('homeAlert').innerHTML, /data-open-privacy/);
  const unreadable = page();
  unreadable.apply(payloadWith([ent('a', 'obsolete', 3e9)]));
  unreadable.acceptReport({ generation: unreadable.state.generation, overview: { unreadableHints: ['/x'], unreadableSystemCount: 0 } });
  unreadable.element('homeAlertBtn').click();
  assert.match(unreadable.element('homeAlert').innerHTML, /data-open-privacy/);
});

test('one rescan control: the old #rescan icon is gone and #homeRefresh is always there and follows busy state', async () => {
  const p = page(async method => method === 'cleanupScan' ? payloadWith([ent('a', 'obsolete', 3e9)]) : assert.fail(method));
  assert.doesNotMatch(p.html, /id="rescan"/);
  assert.doesNotMatch(p.html, /id="homeRefresh"[^>]*\shidden/);
  await p.scan();
  assert.equal(shown(p, 'homeRefresh'), true, 'visible in the normal state');
  assert.equal(p.element('homeRefresh').disabled, false);
  p.state.running = true; p.render();
  assert.equal(p.element('homeRefresh').disabled, true, 'not while a run is under way');
  p.state.running = false; p.state.rootBusy = true; p.render();
  assert.equal(p.element('homeRefresh').disabled, true);
  p.state.rootBusy = false; p.render();
  p.element('homeRefresh').click();
  assert.equal(p.calls.filter(c => c[0] === 'cleanupScan').length, 2, 'clicking it rescans');
});

// ---- 看板 ----
const COLUMNS = ['obsolete', 'rebuildable', 'review', 'locked'];
const TIER_TITLES = { obsolete: '放心清', rebuildable: '可选清', review: '确认后清', locked: '不能删' };
const boardRows = () => [ent('old', 'obsolete', 4e9), ent('npm', 'rebuildable', 3e9), ent('model', 'review', 2e9, { reversible: false }),
  ent('cfg', 'locked', 1e9, { lockReason: '正在使用' }),
  ent('g1', 'rebuildable', 2e9, { group: 'G' }), ent('g2', 'rebuildable', 1e9, { group: 'G' })];
const toBoard = p => p.element('homeViewSeg').click(ev('[data-home-view]', { homeView: 'board' }));
const toTiles = p => p.element('homeViewSeg').click(ev('[data-home-view]', { homeView: 'tiles' }));
const boardHtml = p => p.element('homeBoard').innerHTML;
const columnHtml = (p, tier) => {
  const m = boardHtml(p).match(new RegExp(`<section[^>]*data-column="${tier}"[\\s\\S]*?</section>`));
  assert.ok(m, `column ${tier} rendered`);
  return m[0];
};
const cardIds = (p, tier) => [...columnHtml(p, tier).matchAll(/data-card="([^"]+)"/g)].map(m => m[1]);
const cardHtml = (p, id) => {
  const m = boardHtml(p).match(new RegExp(`<div[^>]*data-card="${reEsc(id)}"[^>]*>[\\s\\S]*?</div>`));
  assert.ok(m, `card ${id} rendered`);
  return m[0];
};
// 点卡片上的勾选框（点卡片别处是打开详情）
const checkEv = id => ({ target: { closest: s => s === '[data-card]' ? { dataset: { card: id } } : s === '[data-check]' ? { dataset: { check: id } } : null } });
const checkCard = (p, id) => p.element('homeBoard').click(checkEv(id));
const dnd = selectors => ({ prevented: false, preventDefault() { this.prevented = true; }, dataTransfer: { setData() {}, effectAllowed: '', dropEffect: '' },
  target: { closest: s => selectors[s] ? { dataset: selectors[s], classList: { add() {}, remove() {}, contains: () => false } } : null } });
async function drag(p, cardId, tier) {
  const start = dnd({ '[data-card]': { card: cardId } });
  p.element('homeBoard').dragstart(start);
  const over = dnd({ '[data-column]': { column: tier } });
  p.element('homeBoard').dragover(over);
  const drop = dnd({ '[data-column]': { column: tier } });
  p.element('homeBoard').drop(drop);
  await tick();
  return { start, over, drop };
}
// 原生换档的替身：改条目的档位并返回新清单
const tierNative = rows => async (method, args) => {
  if (method !== 'cleanupTierSet') assert.fail(method);
  rows.find(r => r.id === args.id).tier = args.tier;
  return { remembered: true, entries: rows.map(r => ({ ...r })) };
};

test('the board toggle is enabled and shows four tier columns with cards of name and size only', () => {
  const p = page();
  assert.doesNotMatch(p.html, /data-home-view="board"[^>]*\sdisabled/);
  assert.match(p.html, /id="homeBoard"[^>]*\shidden/);
  p.apply(payloadWith(boardRows()));
  assert.equal(shown(p, 'homeBoard'), false);
  toBoard(p);
  assert.equal(p.home.state.homeView, 'board');
  assert.equal(shown(p, 'homeBoard'), true);
  assert.equal(shown(p, 'homeTiles'), false);
  assert.deepEqual([...boardHtml(p).matchAll(/data-column="(\w+)"/g)].map(m => m[1]), COLUMNS);
  for (const tier of COLUMNS) assert.match(columnHtml(p, tier), new RegExp(`aria-label="${TIER_TITLES[tier]}"`));
  assert.deepEqual(cardIds(p, 'obsolete'), ['item:old']);
  assert.deepEqual(cardIds(p, 'rebuildable').sort(), ['group:rebuildable:G', 'item:npm']);
  assert.deepEqual(cardIds(p, 'locked'), ['item:cfg']);
  const text = strip(cardHtml(p, 'item:npm')).replace(/\s+/g, ' ').trim();
  assert.equal(text, 'npm 3.0 GB');
  assert.equal(strip(cardHtml(p, 'group:rebuildable:G')).replace(/\s+/g, ' ').trim(), 'G 3.0 GB');
  assert.match(cardHtml(p, 'item:npm'), /aria-label="npm 3\.0 GB 可选清"/);
  // 每列顶上有名字和一句大白话，说明这一档是什么意思
  for (const tier of COLUMNS) {
    const plain = CleanupCore.CLEANUP_TIERS.find(t => t.key === tier).plain;
    assert.ok(plain && plain.length > 8);
    assert.match(columnHtml(p, tier), new RegExp(`class="bcol-name">${TIER_TITLES[tier]}<[\\s\\S]*class="bcol-why">${reEsc(plain)}<`));
  }
  assertQuiet(p);
  toTiles(p);
  assert.equal(shown(p, 'homeBoard'), false);
  assert.equal(shown(p, 'homeTiles'), true);
});

test('dragging a card to another column changes its tier through cleanupTierSet', async () => {
  const rows = boardRows();
  const p = page(tierNative(rows));
  p.apply(payloadWith(rows));
  toBoard(p);
  assert.match(cardHtml(p, 'item:npm'), /draggable="true"/);
  const { start, over, drop } = await drag(p, 'item:npm', 'obsolete');
  assert.equal(start.prevented, false);
  assert.equal(over.prevented, true, 'an allowed column accepts the drop');
  assert.equal(drop.prevented, true);
  assert.deepEqual(p.calls, [['cleanupTierSet', { id: 'npm', tier: 'obsolete' }]]);
  assert.deepEqual(cardIds(p, 'obsolete').sort(), ['item:npm', 'item:old']);
  assert.ok(!cardIds(p, 'rebuildable').includes('item:npm'));
  assert.match(p.element('feedback').textContent, /已移 1 项到「放心清」/);
});

test('dropping a group card moves every entry in it and reports once', async () => {
  const rows = boardRows();
  const p = page(tierNative(rows));
  p.apply(payloadWith(rows));
  toBoard(p);
  await drag(p, 'group:rebuildable:G', 'review');
  assert.deepEqual(p.calls.map(c => c[1].id).sort(), ['g1', 'g2']);
  assert.ok(p.calls.every(c => c[1].tier === 'review'));
  assert.match(p.element('feedback').textContent, /已移 2 项到「确认后清」/);
  assert.ok(cardIds(p, 'review').includes('group:review:G'));
});

test('a locked card cannot be dragged and the locked column rejects drops', async () => {
  const p = page(async m => assert.fail(m));
  p.apply(payloadWith(boardRows()));
  toBoard(p);
  assert.match(cardHtml(p, 'item:cfg'), /draggable="false"/);
  const locked = dnd({ '[data-card]': { card: 'item:cfg' } });
  p.element('homeBoard').dragstart(locked);
  assert.equal(locked.prevented, true, 'dragging a locked card is refused');
  await drag(p, 'item:cfg', 'obsolete');
  // 别的卡片拖进不能删列：不接受，也不换档
  const start = dnd({ '[data-card]': { card: 'item:npm' } });
  p.element('homeBoard').dragstart(start);
  const over = dnd({ '[data-column]': { column: 'locked' } });
  p.element('homeBoard').dragover(over);
  assert.equal(over.prevented, false);
  const drop = dnd({ '[data-column]': { column: 'locked' } });
  p.element('homeBoard').drop(drop);
  await tick();
  assert.equal(drop.prevented, false);
  assert.deepEqual(p.calls, []);
  assert.match(cardHtml(p, 'item:npm'), /draggable="true"/);
  assert.ok(cardIds(p, 'rebuildable').includes('item:npm'));
});

test('safety-held entries cannot be raised: held cards stay put and mixed groups move only the others', async () => {
  const rows = [ent('held', 'review', 3e9, { safetyHold: true }), ent('hg', 'review', 2e9, { group: 'H', safetyHold: true }),
    ent('ok', 'review', 2e9, { group: 'H' }), ent('free', 'review', 1e9)];
  const p = page(tierNative(rows));
  p.apply(payloadWith(rows));
  toBoard(p);
  assert.match(cardHtml(p, 'item:held'), /draggable="false"/);
  const refused = dnd({ '[data-card]': { card: 'item:held' } });
  p.element('homeBoard').dragstart(refused);
  assert.equal(refused.prevented, true);
  assert.match(cardHtml(p, 'item:held'), /type="checkbox"/, 'a held entry can still be ticked on its own');
  await drag(p, 'group:review:H', 'rebuildable');
  assert.deepEqual(p.calls.map(c => c[1].id), ['ok']);
  assert.match(p.element('feedback').textContent, /不能删的项目不能换档/);
});

test('dropping on the card\'s own column does nothing', async () => {
  const p = page(async m => assert.fail(m));
  p.apply(payloadWith(boardRows()));
  toBoard(p);
  const { over, drop } = await drag(p, 'item:npm', 'rebuildable');
  assert.equal(over.prevented, false);
  assert.equal(drop.prevented, false);
  assert.deepEqual(p.calls, []);
});

test('moves are off while scanning, showing the cache, stale or running', async () => {
  for (const [name, set] of [['scanning', p => { p.state.scanning = true; }], ['cached', p => { p.state.fromCache = true; }],
    ['stale', p => { p.state.stale = true; }], ['running', p => { p.state.running = true; }]]) {
    const p = page(async m => assert.fail(`${name}: ${m}`));
    p.apply(payloadWith(boardRows()));
    toBoard(p);
    set(p); p.render();
    assert.match(cardHtml(p, 'item:npm'), /draggable="false"/, name);
    const start = dnd({ '[data-card]': { card: 'item:npm' } });
    p.element('homeBoard').dragstart(start);
    assert.equal(start.prevented, true, name);
    const over = dnd({ '[data-column]': { column: 'obsolete' } });
    p.element('homeBoard').dragover(over);
    assert.equal(over.prevented, false, name);
    p.element('homeBoard').drop(dnd({ '[data-column]': { column: 'obsolete' } }));
    await tick();
    assert.deepEqual(p.calls, [], name);
  }
});

test('a move whose state turns stale before the drop is refused by the page', async () => {
  const rows = boardRows();
  const p = page(tierNative(rows));
  p.apply(payloadWith(rows));
  toBoard(p);
  p.element('homeBoard').dragstart(dnd({ '[data-card]': { card: 'item:npm' } }));
  p.state.stale = true;   // 拖动途中来了新扫描
  p.element('homeBoard').drop(dnd({ '[data-column]': { column: 'obsolete' } }));
  await tick();
  assert.deepEqual(p.calls, []);
});

test('cards are checkable and the selection is the same one the tiles use', () => {
  const p = page();
  p.apply(payloadWith(boardRows()));
  toBoard(p);
  assert.match(cardHtml(p, 'item:old'), /type="checkbox"[^>]*\schecked/, 'safe tier is selected by default');
  assert.doesNotMatch(cardHtml(p, 'item:npm'), /\schecked/);
  checkCard(p, 'item:npm');
  assert.deepEqual([...p.state.checked].sort(), ['npm', 'old']);
  assert.match(cardHtml(p, 'item:npm'), /type="checkbox"[^>]*\schecked/);
  assert.equal(p.element('homeRun').textContent, '7.0 GB');
  assert.equal(p.element('homeRunTop').textContent, '7.0 GB');
  // 组卡片：整组勾选，再点取消；部分选中显示中间状态
  checkCard(p, 'group:rebuildable:G');
  assert.deepEqual([...p.state.checked].sort(), ['g1', 'g2', 'npm', 'old']);
  assert.match(cardHtml(p, 'group:rebuildable:G'), /s-all/);
  toTiles(p);
  assert.match(tileHtml(p, 'item:npm'), /s-all/, 'tiles show what the board selected');
  assert.match(tileHtml(p, 'group:rebuildable:G'), /s-all/);
  clickTile(p, 'item:npm');
  toBoard(p);
  assert.doesNotMatch(cardHtml(p, 'item:npm'), /\schecked/, 'and the other way round');
  p.state.checked.delete('g1'); p.render();
  assert.match(cardHtml(p, 'group:rebuildable:G'), /s-some[^>]*>[\s\S]*data-mixed/);
  checkCard(p, 'group:rebuildable:G');
  assert.ok(p.state.checked.has('g1') && p.state.checked.has('g2'), 'a partly selected group is completed first');
});

test('locked cards and frozen lists cannot be selected from the board; a held card toggles on its own', () => {
  const p = page();
  p.apply(payloadWith([...boardRows(), ent('held', 'review', 1e9, { safetyHold: true })]));
  toBoard(p);
  assert.doesNotMatch(cardHtml(p, 'item:cfg'), /type="checkbox"/);
  const before = [...p.state.checked];
  checkCard(p, 'item:cfg');
  assert.deepEqual([...p.state.checked], before);
  checkCard(p, 'item:held');
  assert.deepEqual([...p.state.checked].sort(), [...before, 'held'].sort());
  checkCard(p, 'item:held');
  assert.deepEqual([...p.state.checked], before);
  p.state.touched.clear();
  p.apply({ ...payloadWith(boardRows()), fromCache: true });
  assert.match(cardHtml(p, 'item:npm'), /type="checkbox"[^>]*\sdisabled/);
  checkCard(p, 'item:npm');
  assert.ok(!p.state.checked.has('npm'));
  assert.equal(p.state.touched.size, 0);
});

test('the board has a run button on top that opens the same confirmation sheet', () => {
  const p = page();
  p.apply(payloadWith(boardRows()));
  assert.equal(shown(p, 'homeRunTop'), false, 'tiles keep the one button below');
  toBoard(p);
  assert.equal(shown(p, 'homeRunTop'), true);
  assert.equal(p.element('homeRunTop').textContent, '4.0 GB');
  assert.equal(p.element('homeRunTop').disabled, false);
  p.element('homeRunTop').click();
  assert.equal(p.state.sheet, 'confirm');
  p.state.sheet = null;
  p.state.checked = new Set(); p.render();
  assert.equal(p.element('homeRunTop').disabled, true);
});

test('choosing 按文件夹 returns to tiles, and 看板 leaves folder view', async () => {
  const p = page(folderNative());
  p.apply(payloadWith(folderEntries()));
  toBoard(p);
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  assert.equal(p.home.state.homeView, 'tiles');
  assert.equal(p.home.state.arrange, 'folder');
  assert.equal(shown(p, 'homeBoard'), false);
  assert.equal(shown(p, 'homeTiles'), true);
  toBoard(p);
  assert.equal(p.home.state.homeView, 'board');
  assert.equal(p.home.state.arrange, 'tier', 'the board only sorts by tier');
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'tier' }));
  assert.equal(p.home.state.homeView, 'board', 'staying on 按档位 keeps the board');
});

test('the last view and arrangement are remembered under roomy.home', async () => {
  const storage = memoryStorage();
  const p = page(folderNative(), { storage });
  p.apply(payloadWith(folderEntries()));
  toBoard(p);
  assert.deepEqual(JSON.parse(storage.data.get('roomy.home')), { homeView: 'board', arrange: 'tier' });
  const again = page(folderNative(), { storage });
  assert.equal(again.home.state.homeView, 'board');
  again.apply(payloadWith(folderEntries()));
  assert.equal(shown(again, 'homeBoard'), true);
  again.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  assert.deepEqual(JSON.parse(storage.data.get('roomy.home')), { homeView: 'tiles', arrange: 'folder' });
  const third = page(folderNative(), { storage });
  assert.deepEqual([third.home.state.homeView, third.home.state.arrange], ['tiles', 'folder']);
  // 存下来的内容坏了或自相矛盾：回到默认
  for (const bad of ['{', '"x"', '{"homeView":"cube","arrange":"zigzag"}']) {
    const q = page(async () => ({ pending: true }), { storage: memoryStorage({ 'roomy.home': bad }) });
    assert.deepEqual([q.home.state.homeView, q.home.state.arrange], ['tiles', 'tier'], bad);
  }
  const mixed = page(async () => ({ pending: true }), { storage: memoryStorage({ 'roomy.home': '{"homeView":"board","arrange":"folder"}' }) });
  assert.deepEqual([mixed.home.state.homeView, mixed.home.state.arrange], ['tiles', 'folder']);
});

test('the page works when localStorage throws on every access', async () => {
  const throwing = { getItem() { throw new Error('denied'); }, setItem() { throw new Error('denied'); } };
  for (const storage of [throwing, BLOCKED]) {
    const rows = boardRows();
    const p = page(tierNative(rows), { storage });
    p.apply(payloadWith(rows));
    assert.deepEqual([p.home.state.homeView, p.home.state.arrange], ['tiles', 'tier']);
    toBoard(p);
    assert.equal(p.home.state.homeView, 'board');
    assert.equal(shown(p, 'homeBoard'), true);
    await drag(p, 'item:npm', 'obsolete');
    assert.deepEqual(p.calls, [['cleanupTierSet', { id: 'npm', tier: 'obsolete' }]]);
    toTiles(p);
    assert.equal(shown(p, 'homeTiles'), true);
  }
});

test('keyboard focus stays on the toggled card checkbox after the board is redrawn', () => {
  const p = page();
  p.apply(payloadWith(boardRows()));
  toBoard(p);
  const focused = [];
  p.element('homeBoard').querySelector = sel => ({ focus() { focused.push(sel); } });
  p.document.activeElement = { dataset: { check: 'item:npm' } };
  checkCard(p, 'item:npm');
  assert.equal(focused.at(-1), '[data-check="item:npm"]');
});

// ---- Task 8：记录与恢复抽屉、健康提醒浮层 ----
const record = { id: 'old', title: 'node_modules', size: 3e9, originalPath: '/p/node_modules', trashPath: '/t/node_modules', canRestore: true, at: '2026-10-30T10:00:00Z' };
function historyNative(extra = {}) {
  let restored = false;
  return async (method, args) => {
    if (extra[method]) return extra[method](args);
    if (method === 'cleanupHistory') return { recoverable: restored ? [] : [record], operations: [{ title: 'npm 缓存', ok: true, at: '2026-10-30T09:00:00Z', trashedTo: '/t/npm' }] };
    if (method === 'cleanupProtections') return [];
    if (method === 'cleanupRestore') { restored = true; return { note: '已还原到原位置', pendingTrash: { count: 0, size: 0 } }; }
    if (method === 'cleanupScan') return payloadWith([ent('a', 'obsolete', 2e9)]);
    assert.fail(method);
  };
}
const confirmRun = async p => {
  await p.element('homeRun').click();
  for (const [, ack] of p.element('sheetBody').innerHTML.matchAll(/data-ack="([^"]+)"/g)) p.events.change({ target: { dataset: { ack }, checked: true } });
  p.events.click(ev('[data-confirm-run]', {}));
  await tick(6);
};
const closeDrawer = { click: p => p.events.click(ev('[data-drawer-close]', {})), escape: p => p.events.keydown({ key: 'Escape' }) };

test('the history icon opens the drawer, lists what can be restored and restores it', async () => {
  const p = page(historyNative());
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  const focus = [];
  p.element('historyPanel').focus = () => focus.push('panel');
  assert.equal(p.element('historyDrawer').hidden, true);
  assert.doesNotMatch(p.html, /id="homeHistory"[^>]*data-view/, 'the icon no longer navigates to a page');
  p.element('homeHistory').click();
  await tick();
  assert.equal(p.element('historyDrawer').hidden, false);
  assert.deepEqual(focus, ['panel'], 'focus moves into the drawer');
  assert.ok(p.calls.some(c => c[0] === 'cleanupHistory'));
  assert.match(p.element('recoveryRows').innerHTML, /node_modules/);
  assert.match(p.element('recoveryRows').innerHTML, /data-restore="old"/);
  assert.match(p.element('historyRows').innerHTML, /npm 缓存/);
  p.events.click(ev('[data-restore]', { restore: 'old' }));
  await tick(8);
  assert.deepEqual(p.calls.filter(c => c[0] === 'cleanupRestore'), [['cleanupRestore', { id: 'old' }]]);
  assert.equal(p.state.recoverable.length, 0);
  assert.doesNotMatch(p.element('recoveryRows').innerHTML, /data-restore="old"/);
  assert.equal(p.element('feedback').textContent, '', 'the restore note stays inside the drawer');
  assert.match(p.element('historyNote').textContent, /已还原到原位置/);
});

test('the drawer closes with its button, the scrim and Escape, and focus returns to the history icon', async () => {
  for (const close of [closeDrawer.click, closeDrawer.escape]) {
    const p = page(historyNative());
    p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
    const focus = [];
    p.element('homeHistory').focus = () => focus.push('icon');
    p.element('homeHistory').click();
    await tick();
    assert.equal(p.element('historyDrawer').hidden, false);
    close(p);
    assert.equal(p.element('historyDrawer').hidden, true);
    assert.deepEqual(focus, ['icon']);
    p.events.keydown({ key: 'Escape' });   // 抽屉关着时 Escape 不会再抢焦点
    assert.deepEqual(focus, ['icon']);
  }
  // 关闭按钮和遮罩共用同一个 data-drawer-close
  assert.match(HTML, /<div class="scrim" data-drawer-close/);
  assert.match(HTML, /<button[^>]*data-drawer-close[^>]*>/);
});

test('the old history page and its nav entry are gone; export and purge live in the drawer, not the top bar', () => {
  assert.doesNotMatch(HTML, /id="historyView"|data-view="history"/);
  const bar = HTML.match(/<div class="home-bar">[\s\S]*?<div class="home-stage">/)[0];
  assert.doesNotMatch(bar, /id="exportReview"|id="purge"|id="reviewStatus"/);
  const drawer = HTML.match(/<div id="historyDrawer"[\s\S]*?<script src/)[0];
  for (const id of ['exportReview', 'purge', 'recoveryRows', 'historyRows', 'refreshHistory', 'openHistoryLog']) assert.match(drawer, new RegExp(`id="${id}"`), id);
});

const swap = { id: 'swap', title: '交换空间快满了', detail: '已用 9 GB / 共 10 GB', advice: '关闭不用的应用或重启可缓解', command: null };
const docker = { id: 'docker:old', title: '失效的 Docker 上下文', detail: '连不上 old', advice: '确认不用后可删掉', command: 'docker context rm old<ctx>' };

test('health: no dot and no popover without reminders; with reminders the popover lists them as plain text', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  assert.doesNotMatch(p.html, /id="homeHealth"[^>]*aria-disabled/, 'the icon is a real control now');
  p.acceptReport({ generation: p.state.generation, health: [] });
  assert.doesNotMatch(p.element('homeHealth').className, /\bdot\b/);
  p.element('homeHealth').click();
  assert.equal(p.element('healthPop').hidden, true, 'nothing to show');
  p.acceptReport({ generation: p.state.generation, health: [swap, docker] });
  assert.match(p.element('homeHealth').className, /\bdot\b/);
  p.element('homeHealth').click();
  assert.equal(p.element('healthPop').hidden, false);
  const html = p.element('healthPop').innerHTML;
  assert.match(html, /交换空间快满了/);
  assert.match(html, /已用 9 GB/);
  assert.match(html, /失效的 Docker 上下文/);
  assert.match(html, /<code[^>]*>docker context rm old&lt;ctx&gt;<\/code>/, 'the command is escaped, copyable text');
  assert.equal([...html.matchAll(/<code/g)].length, 1, 'a finding without a command shows none');
  const buttons = [...html.matchAll(/<button[^>]*>/g)].map(m => m[0]);
  assert.ok(buttons.every(b => /data-health-close/.test(b)), `only a close button, got ${buttons}`);
  assert.deepEqual(p.calls, [], 'opening the popover runs nothing');
  p.events.keydown({ key: 'Escape' });
  assert.equal(p.element('healthPop').hidden, true);
  // 图标再点一次也能收起；点开健康浮层会收起警示浮层
  p.element('homeHealth').click();
  assert.equal(p.element('healthPop').hidden, false);
  p.element('homeHealth').click();
  assert.equal(p.element('healthPop').hidden, true);
});

test('health: findings leave the popover when a new scan clears them', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  p.acceptReport({ generation: p.state.generation, health: [swap] });
  p.element('homeHealth').click();
  assert.equal(p.element('healthPop').hidden, false);
  p.acceptReport({ generation: p.state.generation, health: [] });
  assert.equal(p.element('healthPop').hidden, true);
  assert.doesNotMatch(p.element('homeHealth').className, /\bdot\b/);
});

test('a finished run shows a short status on the home; the detail goes to the drawer, not the banner', async () => {
  const p = page(historyNative({ cleanupRun: () => ({ outcomes: [{ id: 'a', ok: true }], freed: 0, trashed: 2e9, permanent: 0 }),
    cleanupHistory: () => ({ recoverable: [], operations: [] }) }));
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await confirmRun(p);
  assert.ok(p.calls.some(c => c[0] === 'cleanupRun'));
  assert.equal(p.element('feedback').textContent, '');
  assert.equal(p.element('feedback').hidden, true);
  const toast = p.element('homeToast');
  assert.equal(toast.hidden, false);
  const words = strip(toast.innerHTML).trim().replace(/\s+/g, ' ');
  assert.match(words, /^2\.0 GB$/);
  assert.ok([...words].length <= 6);
  assertQuiet(p);
  // 刷新扫描时还有每秒更新进度文字的定时器；短状态的是 4 秒那个
  const hide = p.timers.filter(t => t.ms === 4000);
  assert.equal(hide.length, 1, 'the status hides itself');
  hide[0].fn();
  assert.equal(toast.hidden, true);
  assert.doesNotMatch(p.element('homeHistory').className, /\bdot\b/, 'a clean run raises no flag');
  p.element('homeHistory').click();
  await tick();
  assert.match(p.element('historyRows').innerHTML, /已移到废纸篓 2\.0 GB/);
});

test('a new status replaces the old one and only the latest timer hides it', async () => {
  const p = page();
  p.home.flash('ok', '1 GB');
  p.home.flash('ok', '2 GB');
  assert.match(p.element('homeToast').innerHTML, /2 GB/);
  assert.equal(p.timers[0].cleared, true);
  p.timers[0].fn();   // 被取代的定时器就算触发也不该藏掉新状态
  assert.equal(p.element('homeToast').hidden, false);
  p.timers[1].fn();
  assert.equal(p.element('homeToast').hidden, true);
});

test('a run with failed items is not silent: warning status, flagged history icon and an unfinished entry', async () => {
  const p = page(historyNative({ cleanupRun: () => ({ outcomes: [{ id: 'a', ok: false, message: '被占用' }], freed: 0, trashed: 0, permanent: 0 }),
    cleanupHistory: () => ({ recoverable: [], operations: [] }) }));
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await confirmRun(p);
  assert.equal(p.element('feedback').textContent, '');
  assert.match(p.element('homeToast').className, /\bwarn\b/);
  assert.match(strip(p.element('homeToast').innerHTML), /1 项失败/);
  assertQuiet(p);
  assert.match(p.element('homeHistory').className, /\bdot\b/);
  p.element('homeHistory').click();
  await tick();
  assert.doesNotMatch(p.element('homeHistory').className, /\bdot\b/, 'seen once the drawer is opened');
  assert.match(p.element('historyRows').innerHTML, /未完成/);
  assert.match(p.element('historyRows').innerHTML, /1 项没删掉/);
});

test('license errors skip the permission shortcut, but a plain authorisation failure keeps it', async () => {
  const open = async err => {
    const p = page(async () => { throw new Error(err); });
    await p.scan();
    p.element('homeAlertBtn').click();
    return p.element('homeAlert').innerHTML;
  };
  assert.match(await open('没有访问权限，请授权'), /data-open-privacy/);
  assert.doesNotMatch(await open('试用已结束'), /data-open-privacy/);
  assert.doesNotMatch(await open('License expired'), /data-open-privacy/);
});

// ---- 看板拖放的两处收尾 ----
function bareDocument() {
  const els = new Map();
  const make = () => { const attrs = {}; const classes = new Set();
    return { textContent: '', innerHTML: '', hidden: false, disabled: false, className: '', style: {}, dataset: {}, attrs,
      classList: { add: c => classes.add(c), remove: c => classes.delete(c), contains: c => classes.has(c) },
      setAttribute(k, v) { attrs[k] = String(v); }, getAttribute: k => attrs[k], focus() {}, addEventListener(name, fn) { this[name] = fn; } }; };
  return { els, getElementById: id => { if (!els.has(id)) els.set(id, make()); return els.get(id); }, querySelectorAll: () => [], activeElement: null };
}

test('leaving a column for one of its own children keeps the drop highlight; leaving it for outside clears it', () => {
  const doc = bareDocument();
  const rows = [ent('npm', 'rebuildable', 2e9)];
  const home = HomeUI.create({ document: doc, core: CleanupCore, tiles: TilesCore, layout: RoomyCore.layoutTreemap,
    storage: memoryStorage({ 'roomy.home': '{"homeView":"board","arrange":"tier"}' }), onMove: async () => {} });
  home.update({ entries: rows, checked: new Set(), movable: true });
  const column = { dataset: { column: 'obsolete' }, classList: doc.getElementById('x').classList, contains: node => node === child };
  const child = { name: 'card inside' }, outside = { name: 'elsewhere' };
  const board = doc.getElementById('homeBoard');
  const target = { closest: s => (s === '[data-column]' ? column : s === '[data-card]' ? { dataset: { card: 'item:npm' } } : null) };
  board.dragstart({ target, preventDefault() {}, dataTransfer: { setData() {} } });
  board.dragover({ target, preventDefault() {}, dataTransfer: {} });
  assert.equal(column.classList.contains('drop-ok'), true);
  board.dragleave({ target, relatedTarget: child });
  assert.equal(column.classList.contains('drop-ok'), true, 'moving onto a child is not leaving');
  board.dragleave({ target, relatedTarget: outside });
  assert.equal(column.classList.contains('drop-ok'), false);
  board.dragover({ target, preventDefault() {}, dataTransfer: {} });
  board.dragleave({ target, relatedTarget: null });
  assert.equal(column.classList.contains('drop-ok'), false, 'no related target means the pointer left the page');
});

test('a move that rejects does not become an unhandled rejection', async () => {
  const doc = bareDocument();
  const home = HomeUI.create({ document: doc, core: CleanupCore, tiles: TilesCore, layout: RoomyCore.layoutTreemap,
    storage: memoryStorage({ 'roomy.home': '{"homeView":"board","arrange":"tier"}' }), onMove: () => Promise.reject(new Error('boom')) });
  home.update({ entries: [ent('npm', 'rebuildable', 2e9)], checked: new Set(), movable: true });
  const column = { dataset: { column: 'obsolete' } };
  const board = doc.getElementById('homeBoard');
  const on = (sel, data) => ({ target: { closest: s => (s === sel ? (sel === '[data-column]' ? column : { dataset: data }) : null) }, preventDefault() {}, dataTransfer: { setData() {} } });
  board.dragstart(on('[data-card]', { card: 'item:npm' }));
  board.dragover(on('[data-column]'));
  const seen = [];
  const listener = reason => seen.push(reason);
  process.on('unhandledRejection', listener);
  try { board.drop(on('[data-column]')); await tick(5); } finally { process.off('unhandledRejection', listener); }
  assert.deepEqual(seen, []);
});

// ---- Task 9：侧栏、品牌名与页面路由 ----
const WEB = f => fs.readFileSync(path.join(__dirname, '../web', f), 'utf8');
const SWIFT = fs.readFileSync(path.join(__dirname, '../Sources/main.swift'), 'utf8');
const navHtml = () => HTML.match(/<nav class="workspace-nav"[\s\S]*?<\/nav>/)[0];
const navButtons = () => [...navHtml().matchAll(/<button\b([^>]*)>([\s\S]*?)<\/button>/g)].map(m => ({ attrs: m[1], html: m[2], view: (m[1].match(/data-view="([^"]+)"/) || [])[1], label: strip(m[2]).trim() }));
const SECTIONS = { cleanup: 'home', apps: 'appsView', growth: 'growthView', settings: 'settingsView' };

test('sidebar: brand 腾地儿 on top, then five destinations with an inline icon and the short name', () => {
  const brand = HTML.match(/<div class="brand">[\s\S]*?<\/div>/)[0];
  assert.equal(strip(brand).trim(), '腾地儿');
  assert.ok(HTML.indexOf('class="brand"') < HTML.indexOf('class="workspace-nav"'));
  const buttons = navButtons();
  assert.deepEqual(buttons.map(b => [b.view, b.label]), [['cleanup', '清理'], ['apps', '应用管理'], ['growth', '空间分析'], [undefined, '空间地图'], ['settings', '设置']]);
  for (const b of buttons) {
    assert.match(b.html, /<svg\b[^>]*viewBox/, `${b.view} has an inline svg icon`);
    assert.doesNotMatch(b.html, /<img|src=|href=|url\(/, `${b.view} icon needs no external asset`);
    assert.match(b.html, /fill="none" stroke="currentColor"/, `${b.view} icon follows the text colour`);
  }
  assert.doesNotMatch(navHtml(), /保护清单|维护与设置|腾空间|找占用|记录与恢复/);
  assert.match(navHtml(), /data-view="cleanup" aria-selected="true"/);
  assert.doesNotMatch(HTML, /腾空间|找占用/);
});

test('page ids follow the new routes: settingsView and growthView exist, the old ones are gone', () => {
  for (const id of ['home', 'appsView', 'growthView', 'settingsView']) assert.match(HTML, new RegExp(`<section id="${id}"`), id);
  assert.doesNotMatch(HTML, /maintenanceView|data-view="maintenance"|diskView|historyView/);
  const growth = HTML.match(/<section id="growthView"[\s\S]*?<\/section>/)[0];
  assert.match(growth, /id="growthRefresh"/);
  assert.match(growth, /id="growthRows"/);
  assert.match(growth, /<h1>空间分析<\/h1>/);
  const settings = HTML.match(/<section id="settingsView"[\s\S]*?<\/section>\s*(?=<\/div><\/main>)/)[0];
  assert.match(settings, /<h1>设置<\/h1>/);
  assert.doesNotMatch(settings, /id="growthRows"|id="growthRefresh"|维护与设置|空间占用/);
  assert.doesNotMatch(growth, /空间占用/);
  assert.doesNotMatch(HTML, /protectionView|openProtection|data-view="protection"/, 'the protection list lives inside settings now');
  assert.match(settings, /id="protectionRows"/);
});

test('each sidebar entry shows its own view and hides the others', () => {
  const p = page(historyNative());
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  const shown = () => Object.entries(SECTIONS).filter(([, id]) => !p.element(id).hidden).map(([view]) => view);
  assert.deepEqual(shown(), ['cleanup']);
  for (const view of ['apps', 'growth', 'settings', 'cleanup']) {
    p.events.click(ev('[data-view]', { view }));
    assert.deepEqual(shown(), [view], view);
    assert.equal(p.state.view, view);
  }
  p.events.click(ev('[data-view]', { view: 'maintenance' }));
  assert.equal(p.state.view, 'cleanup', 'the old route name is no longer accepted');
  p.events.click(ev('[data-view]', { view: 'protection' }));
  assert.equal(p.state.view, 'cleanup', 'protection is not a page any more');
});

test('brand 腾地儿 in the window title and app menu; bundle name and executable stay Roomy', () => {
  assert.match(SWIFT, /window\.title = RoomyLocalization\.text\("腾地儿", "Roomy"\)/);
  for (const [zh,en] of [['关于腾地儿','About Roomy'],['隐藏腾地儿','Hide Roomy'],['退出腾地儿','Quit Roomy']]) {
    assert.ok(SWIFT.includes(`title: RoomyLocalization.text("${zh}", "${en}")`), zh);
  }
  assert.doesNotMatch(SWIFT, /关于 Roomy|隐藏 Roomy|退出 Roomy|window\.title = "Roomy"/);
  assert.match(SWIFT, /data-view=settings/);
  assert.doesNotMatch(SWIFT, /data-view=maintenance/);
  const plist = fs.readFileSync(path.join(__dirname, '../Info.plist'), 'utf8');
  assert.match(plist, /<key>CFBundleName<\/key>\s*<string>Roomy<\/string>/);
  assert.match(SWIFT, /RoomyLocalization\.scriptConfig/);
  assert.doesNotMatch(WEB('automation.js'), /maintenanceView|data-view="maintenance"/);
  assert.match(WEB('automation.js'), /settingsView/);
});

test('history icon: a neutral count for what is waiting in the trash, the red dot stays for failures', () => {
  const p = page(historyNative());
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  const badge = p.element('homeHistoryCount');
  assert.equal(badge.hidden, true);
  p.apply({ ...payloadWith([ent('a', 'obsolete', 2e9)]), pendingTrash: { count: 3, size: 5e9 } });
  assert.equal(badge.hidden, false);
  assert.equal(badge.textContent, '3');
  assert.equal(p.element('homeHistory').title, '删除记录与恢复 · 废纸篓 3 项');
  assert.equal(p.element('homeHistory').getAttribute('aria-label'), '删除记录与恢复 · 废纸篓 3 项');
  assert.doesNotMatch(p.element('homeHistory').className, /\bdot\b/, 'pending trash is not an alert');
  assert.match(HTML, /id="homeHistoryCount"[^>]*class="badge-n[^"]*neutral|class="badge-n[^"]*neutral[^"]*"[^>]*id="homeHistoryCount"/);
  p.apply({ ...payloadWith([ent('a', 'obsolete', 2e9)]), pendingTrash: { count: 0, size: 0 } });
  assert.equal(badge.hidden, true);
  assert.equal(p.element('homeHistory').title, '删除记录与恢复');
});

test('a successful run that returned warnings still flags the history icon', async () => {
  const run = warnings => page(historyNative({ cleanupRun: () => ({ outcomes: [{ id: 'a', ok: true }], freed: 2e9, trashed: 2e9, permanent: 0, ...(warnings ? { warnings } : {}) }),
    cleanupHistory: () => ({ recoverable: [], operations: [] }) }));
  const quiet = run();
  quiet.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await confirmRun(quiet);
  assert.doesNotMatch(quiet.element('homeHistory').className, /\bdot\b/);
  const p = run(['清单已过期，部分项目已跳过']);
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await confirmRun(p);
  assert.match(p.element('homeHistory').className, /\bdot\b/, 'warnings are not silent');
  p.element('homeHistory').click();
  await tick();
  assert.doesNotMatch(p.element('homeHistory').className, /\bdot\b/, 'seen once the drawer is opened');
  assert.match(p.element('historyRows').innerHTML, /清单已过期/);
});

test('while the history drawer is open the sidebar and page behind it are inert, and popovers close', async () => {
  assert.match(HTML, /<aside class="sidebar" id="appSidebar"/);
  assert.match(HTML, /<main id="appMain"/);
  const p = page(historyNative());
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  p.acceptReport({ generation: p.state.generation, health: [swap] });
  p.element('homeHealth').click();
  assert.equal(p.element('healthPop').hidden, false);
  assert.ok(!p.element('appSidebar').inert && !p.element('appMain').inert);
  p.element('homeHistory').click();
  await tick();
  assert.equal(p.element('healthPop').hidden, true, 'popovers close when the drawer opens');
  assert.equal(p.element('homeAlert').hidden, true);
  assert.equal(p.element('appSidebar').inert, true);
  assert.equal(p.element('appMain').inert, true);
  assert.ok(!p.element('historyDrawer').inert, 'the drawer itself stays usable');
  closeDrawer.click(p);
  assert.ok(!p.element('appSidebar').inert && !p.element('appMain').inert, 'inert is cleared on close');
  // Escape 关闭同样解除
  p.element('homeHistory').click();
  await tick();
  assert.equal(p.element('appMain').inert, true);
  closeDrawer.escape(p);
  assert.ok(!p.element('appMain').inert);
});

// ---- Task 10：保护清单并入设置 ----
function protectionNative(initial = [{ id: 'p1', title: '我的相册缓存', path: '/x/photos' }]) {
  let list = initial;
  return async (method, args) => {
    if (method === 'cleanupProtections') return list;
    if (method === 'cleanupHistory') return { recoverable: [], operations: [] };
    if (method === 'cleanupProtect') {
      list = args.protected ? [...list, { id: args.id, title: args.id, path: `/x/${args.id}` }] : list.filter(e => e.id !== args.id);
      return { protections: list, warnings: [], entries: [] };
    }
    assert.fail(method);
  };
}
const openSettings = async p => { p.events.click(ev('[data-view]', { view: 'settings' })); await tick(6); };

test('opening settings loads the protection list with its count; removing goes through the same bridge call', async () => {
  const p = page(protectionNative());
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await openSettings(p);
  assert.ok(p.calls.some(c => c[0] === 'cleanupProtections'));
  assert.match(p.element('protectionRows').innerHTML, /我的相册缓存/);
  assert.match(p.element('protectionRows').innerHTML, /data-unprotect="p1"/);
  assert.equal(p.element('protectionCount').textContent, '1');
  p.events.click(ev('[data-unprotect]', { unprotect: 'p1' }));
  await tick(6);
  assert.deepEqual(p.calls.filter(c => c[0] === 'cleanupProtect'), [['cleanupProtect', { id: 'p1', protected: false }]]);
  assert.doesNotMatch(p.element('protectionRows').innerHTML, /data-unprotect="p1"/);
  assert.equal(p.element('protectionCount').textContent, '0');
  assert.match(p.element('protectionRows').innerHTML, /还没有保护项目/);
});

test('adding protection from settings picks a current scan item and calls cleanupProtect', async () => {
  const p = page(protectionNative([]));
  p.apply(payloadWith([ent('a', 'obsolete', 2e9), ent('held', 'locked', 1e9), ent('mine', 'rebuildable', 3e9, { userProtected: true, selectable: false })]));
  await openSettings(p);
  const options = p.element('protectionAdd').innerHTML;
  assert.match(options, /value="a"/);
  assert.doesNotMatch(options, /value="held"|value="mine"/, 'locked and already-protected items cannot be added');
  p.element('protectionAdd').value = 'a';
  p.events.click(ev('[data-protect-add]', {}));
  await tick(6);
  assert.deepEqual(p.calls.filter(c => c[0] === 'cleanupProtect'), [['cleanupProtect', { id: 'a', protected: true }]]);
  assert.equal(p.element('protectionCount').textContent, '1');
  assert.match(p.element('protectionRows').innerHTML, /data-unprotect="a"/);
});

test('adding protection is refused on a cached or stale list', async () => {
  const p = page(protectionNative([]));
  p.apply({ ...payloadWith([ent('a', 'obsolete', 2e9)]), fromCache: true });
  await openSettings(p);
  p.element('protectionAdd').value = 'a';
  p.events.click(ev('[data-protect-add]', {}));
  await tick(4);
  assert.equal(p.calls.filter(c => c[0] === 'cleanupProtect').length, 0);
});

// ---- Task 11：Task 10 遗留的小问题 ----
test('settings loads the protection list on its own: a failing cleanupHistory cannot blank 保护清单', async () => {
  const base = protectionNative();
  const p = page(async (method, args) => { if (method === 'cleanupHistory') throw new Error('历史读不了'); return base(method, args); });
  p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await openSettings(p);
  assert.match(p.element('protectionRows').innerHTML, /我的相册缓存/);
  assert.match(p.element('protectionRows').innerHTML, /data-unprotect="p1"/);
  assert.equal(p.element('protectionCount').textContent, '1');
  assert.doesNotMatch(p.element('protectionRows').innerHTML, /读取失败/);
  assert.match(p.element('historyRows').innerHTML, /历史读不了/, 'the history rows carry their own error');
  // 反过来：保护清单读失败，历史照常
  const q = page(async (method, args) => { if (method === 'cleanupProtections') throw new Error('保护读不了'); return base(method, args); });
  q.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await openSettings(q);
  assert.match(q.element('protectionRows').innerHTML, /保护读不了/);
  assert.doesNotMatch(q.element('historyRows').innerHTML, /保护读不了|读取失败/);
});

test('the add-protection select and button are visibly disabled while running, cached or stale', async () => {
  const states = {
    ready: [{}, false],
    cached: [{ fromCache: true }, true],
  };
  for (const [name, [extra, off]] of Object.entries(states)) {
    const p = page(protectionNative([]));
    p.apply({ ...payloadWith([ent('a', 'obsolete', 2e9)]), ...extra });
    await openSettings(p);
    assert.equal(p.element('protectionAdd').disabled, off, `select ${name}`);
    assert.equal(p.element('protectionAddBtn').disabled, off, `button ${name}`);
  }
  const stale = page(protectionNative([]));
  stale.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await openSettings(stale);
  stale.state.stale = true; stale.render();
  assert.equal(stale.element('protectionAdd').disabled, true);assert.equal(stale.element('protectionAddBtn').disabled, true);
  const running = page(protectionNative([]));
  running.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await openSettings(running);
  running.state.running = true; running.render();
  assert.equal(running.element('protectionAdd').disabled, true);assert.equal(running.element('protectionAddBtn').disabled, true);
  running.state.running = false; running.render();
  assert.equal(running.element('protectionAddBtn').disabled, false);
  const empty = page(protectionNative([]));
  empty.apply(payloadWith([ent('held', 'locked', 1e9)]));
  await openSettings(empty);
  assert.equal(empty.element('protectionAddBtn').disabled, true, 'nothing to add');
});

test('protecting from settings drops the item from the selection', async () => {
  const p = page(async (method, args) => {
    if (method === 'cleanupProtections') return [];
    if (method === 'cleanupHistory') return { recoverable: [], operations: [] };
    assert.equal(method, 'cleanupProtect');
    return { protections: [{ id: 'a', title: 'a', path: '/x/a' }], warnings: [],
      entries: [ent('a', 'obsolete', 2e9, { userProtected: true, selectable: false }), ent('b', 'obsolete', 1e9)] };
  });
  p.apply(payloadWith([ent('a', 'obsolete', 2e9), ent('b', 'obsolete', 1e9)]));
  assert.ok(p.state.checked.has('a') && p.state.checked.has('b'), 'obsolete items start selected');
  await openSettings(p);
  p.element('protectionAdd').value = 'a';
  p.events.click(ev('[data-protect-add]', {}));
  await tick(6);
  assert.equal(p.state.checked.has('a'), false);
  assert.equal(p.state.checked.has('b'), true);
});

// ---- Task 12 视觉检查的修正 ----
test('demo mode (not native) serves demo folder nodes: drill in, an entry item, an unreadable block and the rest', async () => {
  const p = page(async m => assert.fail(`no native call expected: ${m}`), { live: false });
  p.apply(CleanupCore.demoPayload());
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  assert.doesNotMatch(p.element('homeTiles').innerHTML, /home-pending/, 'no endless spinner in demo');
  const ids = tileIds(p);
  assert.ok(ids.some(i => i.startsWith('folder:')) && ids.some(i => i.startsWith('unreadable:')) && ids.some(i => i.startsWith('rest:')));
  const first = [...p.home.state.layer.values()].find(t => t.kind === 'folder' && t.drillable);
  assert.ok(first, 'a folder with children exists');
  clickTile(p, first.id);
  await tick();
  assert.deepEqual(p.home.state.zoom, [first.path]);
  assert.ok(tileIds(p).some(i => i.startsWith('item:')), 'an entry-backed item shows below it');
  assert.equal(p.calls.length, 0);
  p.element('homeBack').click();
  await tick();
  assert.deepEqual(p.home.state.zoom, []);
});

test('demo folder nodes only reference entries of the demo list and every level has a total', () => {
  const demo = CleanupCore.demoPayload(), known = new Set(demo.entries.map(e => e.id));
  const seen = [];
  (function walk(path) {
    const r = CleanupCore.demoFolders(path);
    assert.ok(Array.isArray(r.nodes) && r.nodes.length, path);
    assert.ok(r.total > 0, path);
    for (const n of r.nodes) {
      if (n.entryID) { assert.ok(known.has(n.entryID), n.entryID); seen.push(n.entryID); }
      if (n.hasChildren) walk(n.path);
    }
  })('/');
  assert.ok(seen.length >= 1);
  assert.deepEqual(CleanupCore.demoFolders('/nowhere').nodes, []);
});

test('the non-native notice says 腾地儿 and stays on the page that raised it', () => {
  const p = page(async m => assert.fail(m), { live: false });
  p.apply(CleanupCore.demoPayload());
  p.events.click(ev('[data-view]', { view: 'settings' }));
  p.element('licenseRefresh').click();
  assert.match(p.element('feedback').textContent, /腾地儿/);
  assert.doesNotMatch(p.element('feedback').textContent, /Roomy/);
  assert.equal(p.element('feedback').hidden, false);
  p.events.click(ev('[data-view]', { view: 'cleanup' }));
  assert.equal(p.element('feedback').textContent, '');
  assert.equal(p.element('feedback').hidden, true, 'no sentence left on the first screen');
});

test('the sidebar has no extra caption under the four entries', () => {
  assert.doesNotMatch(HTML, /sidebar-caption|本机存储管理/);
  assert.doesNotMatch(fs.readFileSync(path.join(__dirname, '../web/shell.css'), 'utf8'), /sidebar-caption/);
});

test('the home fills the window by flexing, so a visible banner shrinks the tiles instead of clipping the run button', () => {
  const css = fs.readFileSync(path.join(__dirname, '../web/shell.css'), 'utf8');
  assert.doesNotMatch(css, /\.home\{[^}]*height:calc\(100vh/, 'no fixed viewport height on the home');
  assert.match(css, /\.wrap:has\(#home:not\(\[hidden\]\)\)\{[^}]*display:flex;[^}]*flex-direction:column/);
  assert.match(css, /\.home\{[^}]*flex:1 1 0/);
});

test('every board card has a title with the full name, even when the visible label is cut off', () => {
  const long = 'Worktree · momobird-t12-a-with-a-very-long-branch-name（Valley）';
  const p = page();
  p.apply(payloadWith([ent('w', 'obsolete', 3e9, { title: long })]));
  toBoard(p);
  const card = p.element('homeBoard').innerHTML.match(/<div class="kcard[^>]*>/)[0];
  assert.match(card, new RegExp(`title="${reEsc(long)}[^"]*"`));
});

// ---- final review fixes ----
const runBytes = p => p.element('homeRun').textContent;
const sheetLines = p => {
  const body = strip(p.element('sheetBody').innerHTML);
  const trash = (body.match(/移到废纸篓：([\d.]+ [KMGT]?B)/) || [])[1];
  const perm = (body.match(/永久删除：([\d.]+ [KMGT]?B)/) || [])[1] || null;
  return { trash, perm, body };
};
const sheetTotal = p => {
  const plan = CleanupCore.confirmationPlan(p.state.entries, p.state.checked);
  return CleanupCore.formatBytes(plan.trashBytes + plan.permanentBytes);
};

test('final: a checked item that comes back locked or protected leaves the selection, the button and the sheet', () => {
  const p = page();
  p.apply(payloadWith([ent('m', 'review', 5e9), ent('n', 'rebuildable', 2e9), ent('o', 'obsolete', 1e9)]));
  clickTile(p, 'item:m'); clickTile(p, 'item:n');
  assert.deepEqual([...p.state.checked].sort(), ['m', 'n', 'o']);
  p.apply(payloadWith([ent('m', 'locked', 5e9, { selectable: true }), ent('n', 'rebuildable', 2e9, { userProtected: true }), ent('o', 'obsolete', 1e9)]));
  assert.deepEqual([...p.state.checked], ['o']);
  p.element('homeRun').click();
  assert.equal(runBytes(p), '1.0 GB');
  assert.equal(sheetLines(p).trash, '1.0 GB');
  assert.doesNotMatch(p.element('sheetBody').innerHTML, /data-ack="m"/);
  assert.equal(sheetTotal(p), runBytes(p));
});

test('final: a safety-held item is ticked and unticked on its own, counted, and confirmed per item in the sheet', () => {
  const p = page();
  p.apply(payloadWith([ent('m', 'review', 5e9), ent('o', 'obsolete', 1e9)]));
  clickTile(p, 'item:m');
  p.apply(payloadWith([ent('m', 'review', 5e9, { safetyHold: true, tierReason: '有进程正在使用' }), ent('o', 'obsolete', 1e9)]));
  assert.ok(p.state.checked.has('m'), 'still selected after the rescan');
  const tile = tileHtml(p, 'item:m');
  assert.doesNotMatch(tile, /\binert\b/);
  assert.match(tile, /c-review/);
  assert.equal(runBytes(p), '6.0 GB');
  clickTile(p, 'item:m');
  assert.ok(!p.state.checked.has('m'));
  assert.equal(runBytes(p), '1.0 GB');
  clickTile(p, 'item:m');
  assert.ok(p.state.checked.has('m'));
  p.element('homeRun').click();
  assert.equal(sheetLines(p).trash, '6.0 GB');
  assert.match(p.element('sheetBody').innerHTML, /data-ack="m"/);
  assert.equal(p.element('confirmRun').disabled, true, 'needs the per-item confirmation');
  assert.equal(sheetTotal(p), runBytes(p));
});

test('final: right-click and select-all skip a held member even after it was ticked by hand', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'review', 2e9, { group: 'G' }), ent('h', 'review', 1e9, { group: 'G', safetyHold: true })]));
  p.element('homeTiles').contextmenu(tileEv('group:review:G'));
  assert.deepEqual([...p.state.checked], ['a']);
  clickTile(p, 'group:review:G');
  clickTile(p, 'item:h');
  assert.deepEqual([...p.state.checked].sort(), ['a', 'h']);
  assert.equal(p.element('homeSelectAll').getAttribute('aria-pressed'), 'true', 'the group counts only what it can select');
  p.element('homeSelectAll').click();
  assert.deepEqual([...p.state.checked], ['h'], 'select-all off leaves the hand-ticked held item');
  p.element('homeSelectAll').click();
  assert.deepEqual([...p.state.checked].sort(), ['a', 'h']);
});

test('final: the run button and the sheet agree when a selected child sits inside a selected parent', () => {
  const p = page();
  p.apply(payloadWith([ent('p', 'obsolete', 10e9, { path: '/x/p' }), ent('c', 'obsolete', 4e9, { path: '/x/p/c' }),
    ent('d', 'obsolete', 2e9, { path: undefined, reversible: false })]));
  assert.equal(runBytes(p), '12.0 GB');
  p.element('homeRun').click();
  const lines = sheetLines(p);
  assert.equal(lines.trash, '10.0 GB');
  assert.equal(lines.perm, '2.0 GB');
  assert.equal(sheetTotal(p), runBytes(p));
});

test('final: a held entry in the folder view is selectable from the live list even when native says no', async () => {
  const nodes = [{ path: '/Users/me/held', name: 'held', size: 5e9, tier: 'review', entryID: 'h', selectable: false, hasChildren: false, unreadable: false }];
  const p = page(async m => (m === 'cleanupFolders' ? { nodes, total: 5e9, parent: null } : assert.fail(m)));
  p.apply(payloadWith([ent('h', 'review', 5e9, { path: '/Users/me/held', safetyHold: true })]));
  p.home.setArrange('folder');
  await tick();
  clickTile(p, 'item:h');
  assert.deepEqual([...p.state.checked], ['h']);
});

test('final: board column totals count nested entries once', () => {
  const p = page();
  p.apply(payloadWith([ent('p', 'obsolete', 10e9, { path: '/x/p' }), ent('c', 'obsolete', 4e9, { path: '/x/p/c', group: 'C' }),
    ent('c2', 'obsolete', 1e9, { path: '/y/c2', group: 'C' })]));
  toBoard(p);
  assert.match(columnHtml(p, 'obsolete'), /bcol-size">11\.0 GB</);
});

test('final: a native unreadable folder node (size 0) still draws a 读不到 block with a reason and the permission guide', async () => {
  const nodes = [
    { path: '/Users/me', name: 'me', size: 60e9, tier: null, entryID: null, selectable: false, hasChildren: true, unreadable: false },
    { path: '/Users/me/Library/Mail', name: 'Mail', size: 0, tier: null, entryID: null, selectable: false, hasChildren: false, unreadable: true }];
  const p = page(async m => (m === 'cleanupFolders' ? { nodes, total: 60e9, parent: null } : m === 'maintenancePrivacySettings' ? {} : assert.fail(m)));
  p.apply(payloadWith([ent('a', 'obsolete', 3e9)]));
  p.home.setArrange('folder');
  await tick();
  assert.ok(tileIds(p).includes('unreadable:/Users/me/Library/Mail'), `tiles: ${tileIds(p)}`);
  const html = tileHtml(p, 'unreadable:/Users/me/Library/Mail');
  assert.match(html, /aria-label="Mail 读不到"/);
  assert.doesNotMatch(html, /0 B/);
  p.element('homeTiles').mouseover(tileEv('unreadable:/Users/me/Library/Mail'));
  const tip = p.element('tileTip').innerHTML;
  assert.doesNotMatch(tip, /0 B/);
  assert.match(tip, /读不到/);
  assert.match(tip, /tip-why/, 'the tip says why');
  assert.match(tip, /\/Users\/me\/Library\/Mail/);
  clickTile(p, 'unreadable:/Users/me/Library/Mail');
  assert.equal(p.element('homeAlert').hidden, false);
  assert.match(p.element('homeAlert').innerHTML, /完全磁盘访问权限/);
});

test('final: an inert tile or card explains why: lock reason, else tier reason, else evidence', () => {
  const p = page();
  p.apply(payloadWith([ent('a', 'locked', 3e9, { tierReason: '系统目录' }), ent('b', 'locked', 2e9, { evidence: '正在被 Docker 使用' }),
    ent('c', 'locked', 1e9, { lockReason: '登录态', tierReason: '别的' }), ent('ok', 'obsolete', 1e9)]));
  const tipOf = id => { p.element('homeTiles').mouseover(tileEv(id)); return p.element('tileTip').innerHTML; };
  assert.match(tipOf('item:a'), /tip-why">系统目录/);
  assert.match(tipOf('item:b'), /tip-why">正在被 Docker 使用/);
  assert.match(tipOf('item:c'), /tip-why">登录态/);
  toBoard(p);
  assert.match(cardHtml(p, 'item:a'), /title="[^"]*系统目录"/);
  assert.match(cardHtml(p, 'item:b'), /title="[^"]*正在被 Docker 使用"/);
  assert.doesNotMatch(cardHtml(p, 'item:ok'), /title="[^"]*·/, 'a selectable card keeps the plain title');
});

test('final: a folder-view entry tile tips the entry it selects (title and size) plus the folder path', async () => {
  const nodes = [{ path: '/Users/me/.npm/_cacache', name: '_cacache', size: 2e9, tier: 'rebuildable', entryID: 'npm', selectable: true, hasChildren: false, unreadable: false }];
  const p = page(async m => (m === 'cleanupFolders' ? { nodes, total: 2e9, parent: null } : assert.fail(m)));
  p.apply(payloadWith([ent('npm', 'rebuildable', 5e9, { title: 'npm 下载缓存', path: '/Users/me/.npm' })]));
  p.home.setArrange('folder');
  await tick();
  p.element('homeTiles').mouseover(tileEv('item:npm'));
  const tip = p.element('tileTip').innerHTML;
  assert.match(tip, /<strong>npm 下载缓存<\/strong>/);
  assert.match(tip, /tip-size">5\.0 GB/);
  assert.match(tip, /tip-path">\/Users\/me\/\.npm\/_cacache/);
});

test('final: removing protection is blocked while scanning, cached or stale, like 加入保护', async () => {
  for (const [name, set] of [['scanning', p => { p.state.scanning = true; }], ['stale', p => { p.state.stale = true; }],
    ['cached', p => { p.state.fromCache = true; }]]) {
    const p = page(protectionNative());
    p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
    await openSettings(p);
    assert.doesNotMatch(p.element('protectionRows').innerHTML, /data-unprotect="p1"[^>]*disabled/, `${name}: enabled on a fresh list`);
    set(p); p.render();
    assert.match(p.element('protectionRows').innerHTML, /data-unprotect="p1"[^>]*disabled/, name);
    assert.match(p.element('protectionRows').innerHTML, /data-unprotect="p1"[^>]*title="清单不是最新的/, name);
    p.events.click(ev('[data-unprotect]', { unprotect: 'p1' }));
    await tick(6);
    assert.equal(p.calls.filter(c => c[0] === 'cleanupProtect').length, 0, name);
    assert.match(p.element('protectionRows').innerHTML, /我的相册缓存/, `${name}: the list is not blanked`);
  }
  // 扫描中连加入保护也不行
  const q = page(protectionNative([]));
  q.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
  await openSettings(q);
  q.state.scanning = true; q.render();
  assert.equal(q.element('protectionAddBtn').disabled, true);
});

test('final: the confirm sheet is a modal dialog; the page behind is inert and focus returns to the button that opened it', () => {
  assert.match(HTML, /<aside class="panel" id="sheetPanel" role="dialog" aria-modal="true" aria-labelledby="sheetTitle"/);
  for (const opener of ['homeRun', 'homeRunTop']) {
    for (const close of [p => p.events.click(ev('[data-close]', {})), p => p.events.keydown({ key: 'Escape' })]) {
      const p = page();
      p.apply(payloadWith([ent('a', 'obsolete', 2e9)]));
      const focus = [];
      p.element('homeRun').focus = () => focus.push('homeRun');
      p.element('homeRunTop').focus = () => focus.push('homeRunTop');
      p.element(opener).click();
      assert.equal(p.element('sheet').hidden, false);
      assert.equal(p.element('appSidebar').inert, true, opener);
      assert.equal(p.element('appMain').inert, true, opener);
      close(p);
      assert.equal(p.element('sheet').hidden, true);
      assert.ok(!p.element('appSidebar').inert && !p.element('appMain').inert, 'inert is cleared on close');
      assert.deepEqual(focus, [opener]);
    }
  }
});

test('final: Chinese UI prose says 腾地儿, not Roomy (the macOS privacy hint keeps the bundle name)', () => {
  const prose = [WEB('cleanup-core.js'), WEB('preferences-ui.js'), WEB('automation.js'),
    HTML.replace(/<title>[^<]*<\/title>/, '').replace(/<details[^>]*id="footprintDetails"[\s\S]*?<\/details>/, '').replace(/<section class="card set-block" id="scanBlock"[\s\S]*?<\/section>/, '')];
  for (const src of prose) assert.doesNotMatch(src, /Roomy[ ]?[一-鿿]|[一-鿿][ ]?Roomy/);
  assert.match(HTML, /在隐私与安全性里为 Roomy 打开/, 'the privacy hint names what System Settings lists');
});

test('final: the GUI no longer computes, emits or caches the unconsumed unexplained-dirs result', () => {
  const handlers = fs.readFileSync(path.join(__dirname, '../Sources/Handlers.swift'), 'utf8');
  assert.doesNotMatch(handlers, /cleanupUnexplained|"unexplained"|UnexplainedSpace\.find|unexplainedPayload/);
  assert.ok(!fs.existsSync(path.join(__dirname, '../Sources/Scanner/Management/DiskScanSession.swift')), 'DiskScanSession is gone');
  assert.match(handlers, /ScanPipeline\.folderWalk/, 'the folder walk itself stays');
});

test('board columns are split into category sections with plain names', () => {
  const p = page();
  p.apply(payloadWith([ent('gradle', 'obsolete', 5e9, { category: 'devcache' }), ent('dd', 'obsolete', 3e9, { category: 'xcode' }),
    ent('n1', 'rebuildable', 2e9, { category: 'deps', group: 'node_modules' }), ent('n2', 'rebuildable', 1e9, { category: 'deps', group: 'node_modules' }),
    ent('odd', 'review', 1e9)]));
  toBoard(p);
  const sections = tier => [...columnHtml(p, tier).matchAll(/data-section="(\w+)"><h4>([^<]+)</g)].map(m => [m[1], m[2]]);
  assert.deepEqual(sections('obsolete'), [['devcache', '开发缓存'], ['xcode', 'Xcode 与模拟器']]);
  assert.deepEqual(sections('rebuildable'), [['deps', '项目依赖与构建产物']]);
  assert.deepEqual(sections('review'), [['other', '其他']]);
  assert.deepEqual(cardIds(p, 'rebuildable'), ['group:rebuildable:node_modules']);
  assertQuiet(p);
});

// 详情面板：点卡片（不是勾选框）打开
const openCard = (p, id) => p.element('homeBoard').click(ev('[data-card]', { card: id }));
const detailHtml = p => p.element('homeDetail').innerHTML;
const detailEv = (selector, dataset) => ({ target: { closest: s => (s === selector ? { dataset } : null) } });
const nmRows = () => [ent('nm1', 'rebuildable', 1e9, { group: 'node_modules', path: '/code/a/node_modules', tierReason: '被 git 忽略' }),
  ent('nm2', 'rebuildable', 3e9, { group: 'node_modules', path: '/code/b/node_modules' }),
  ent('nm3', 'rebuildable', 2e9, { group: 'node_modules', path: '/code/c/node_modules', safetyHold: true, tier: 'review' }),
  ent('cfg', 'locked', 1e9, { lockReason: '正在使用', group: 'Docker' }), ent('cfg2', 'locked', 2e9, { lockReason: '登录态', group: 'Docker' })];

test('clicking a card opens its detail: every folder in it, biggest first, each checkable on its own', () => {
  const p = page();
  p.apply(payloadWith(nmRows()));
  toBoard(p);
  assert.equal(p.element('homeDetail').hidden, true);
  openCard(p, 'group:rebuildable:node_modules');
  assert.equal(p.element('homeDetail').hidden, false);
  assert.equal(p.state.checked.size, 0, 'opening does not select anything');
  const html = detailHtml(p);
  assert.deepEqual([...html.matchAll(/data-detail-row="([^"]+)"/g)].map(m => m[1]), ['nm2', 'nm1']);
  assert.match(html, /node_modules<\/strong><span class="dtier">可选清 · 2 项<\/span><span class="dtotal">4\.0 GB</);
  assert.match(html, /\/code\/a\/node_modules[\s\S]*被 git 忽略/);
  assert.match(html, /class="bcol-why">也能删/);
  p.element('homeDetail').click(detailEv('[data-detail-check]', { detailCheck: 'nm1' }));
  assert.deepEqual([...p.state.checked], ['nm1']);
  assert.match(detailHtml(p), /data-detail-check="nm1"[^>]*\schecked/);
  assert.match(cardHtml(p, 'group:rebuildable:node_modules'), /s-some/, 'the card shows the partial selection');
  assert.equal(p.element('homeRun').textContent, '1.0 GB');
  p.element('homeDetail').click(detailEv('[data-detail-check]', { detailCheck: 'nm1' }));
  assert.equal(p.state.checked.size, 0);
  p.element('homeDetail').click(detailEv('[data-detail-close]', {}));
  assert.equal(p.element('homeDetail').hidden, true);
});

test('clicking anywhere on a detail row ticks it like its checkbox; the expanded contents do not', () => {
  const p = page();
  p.apply(payloadWith(nmRows()));
  toBoard(p);
  openCard(p, 'group:rebuildable:node_modules');
  assert.match(detailHtml(p), /class="drow pick" data-detail-row="nm1"/);
  p.element('homeDetail').click(detailEv('[data-detail-row]', { detailRow: 'nm1' }));
  assert.deepEqual([...p.state.checked], ['nm1']);
  assert.match(detailHtml(p), /data-detail-check="nm1"[^>]*\schecked/);
  const inContents = { target: { closest: s => (s === '.dkids' ? {} : s === '[data-detail-row]' ? { dataset: { detailRow: 'nm1' } } : null) } };
  p.element('homeDetail').click(inContents);
  assert.deepEqual([...p.state.checked], ['nm1'], 'reading what is inside does not untick the folder');
  p.element('homeDetail').click(detailEv('[data-detail-row]', { detailRow: 'nm1' }));
  assert.equal(p.state.checked.size, 0);
  openCard(p, 'group:locked:Docker');
  assert.doesNotMatch(detailHtml(p), /drow pick/);
  p.element('homeDetail').click(detailEv('[data-detail-row]', { detailRow: 'cfg' }));
  assert.equal(p.state.checked.size, 0, 'a locked row cannot be picked by its row either');
});

test('locked cards open too, to show why; their rows have no checkbox and cannot be picked', () => {
  const p = page();
  p.apply(payloadWith(nmRows()));
  toBoard(p);
  openCard(p, 'group:locked:Docker');
  const html = detailHtml(p);
  assert.doesNotMatch(html, /data-detail-check/);
  assert.match(html, /正在使用/);
  assert.match(html, /登录态/);
  p.element('homeDetail').click(detailEv('[data-detail-check]', { detailCheck: 'cfg' }));
  assert.equal(p.state.checked.size, 0);
  p.events.keydown({ key: 'Escape' });
  assert.equal(p.element('homeDetail').hidden, true, 'Escape closes the detail');
});

test('a frozen list shows the detail with disabled checkboxes; a new list without the card closes it', () => {
  const p = page();
  p.apply({ ...payloadWith(nmRows()), fromCache: true });
  toBoard(p);
  openCard(p, 'group:rebuildable:node_modules');
  assert.match(detailHtml(p), /data-detail-check="nm2"[^>]*\sdisabled/);
  assert.doesNotMatch(detailHtml(p), /drow pick/);
  p.element('homeDetail').click(detailEv('[data-detail-check]', { detailCheck: 'nm2' }));
  p.element('homeDetail').click(detailEv('[data-detail-row]', { detailRow: 'nm2' }));
  assert.equal(p.state.checked.size, 0);
  p.apply(payloadWith([ent('other', 'obsolete', 1e9)]));
  assert.equal(p.element('homeDetail').hidden, true);
});

test('expanding a folder lists what is inside it, read only, and collapses again without asking twice', async () => {
  const p = page(async (method, args) => {
    assert.equal(method, 'cleanupEntryContents');
    if (args.id === 'nm1') throw new Error('这一项没有可以展开的文件夹');
    return { path: '/code/b/node_modules', children: [{ name: '.pnpm', size: 2e9, isDir: true }, { name: 'yarn.lock', size: 1e6, isDir: false }], moreCount: 3, moreSize: 5e6 };
  });
  p.apply(payloadWith(nmRows()));
  toBoard(p);
  openCard(p, 'group:rebuildable:node_modules');
  p.element('homeDetail').click(detailEv('[data-detail-open]', { detailOpen: 'nm2' }));
  assert.match(detailHtml(p), /正在统计/);
  await tick();
  const html = detailHtml(p);
  assert.match(html, /\.pnpm\/<\/span><span>2\.0 GB/);
  assert.match(html, /yarn\.lock<\/span><span>1\.0 MB/);
  assert.match(html, /其余 3 项<\/span><span>5\.0 MB/);
  assert.match(html, /data-detail-open="nm2" aria-expanded="true">收起/);
  assert.doesNotMatch(html.match(/class="dkids">[\s\S]*?<\/div><\/div>/)[0], /checkbox/, 'contents cannot be ticked');
  p.element('homeDetail').click(detailEv('[data-detail-open]', { detailOpen: 'nm2' }));
  assert.doesNotMatch(detailHtml(p), /\.pnpm/);
  p.element('homeDetail').click(detailEv('[data-detail-open]', { detailOpen: 'nm2' }));
  assert.match(detailHtml(p), /\.pnpm/);
  assert.equal(p.calls.filter(([m]) => m === 'cleanupEntryContents').length, 1, 'opened contents are kept while the list is the same');
  p.element('homeDetail').click(detailEv('[data-detail-open]', { detailOpen: 'nm1' }));
  await tick();
  assert.match(detailHtml(p), /这一项没有可以展开的文件夹/);
  assert.deepEqual(p.calls.filter(([m]) => m === 'cleanupEntryContents').map(([, a]) => a.id), ['nm2', 'nm1']);
});

test('folder tiles say how much is freeable inside and fill with water by safe and optional share', async () => {
  const p = page(folderNative());
  p.apply(payloadWith([...folderEntries(), ent('nm', 'rebuildable', 10e9, { path: '/Users/me/docs/app/node_modules' }),
    ent('chat', 'review', 5e9, { path: '/Users/me/docs/chats' }), ent('dock', 'obsolete', 9e9, { path: undefined, source: 'docker' })]));
  p.element('homeArrange').click(ev('[data-arrange]', { arrange: 'folder' }));
  await tick();
  // 顶层的 me（60 GB）里：放心清 20 GB（cache），可选清 10 GB（node_modules）；锁住的、确认后清的、没有路径的不算
  const me = tileHtml(p, 'folder:/Users/me');
  assert.match(me, /class="tile c-folder k-folder[^"]* has-free"/);
  assert.match(me, /<span class="tile-free">可腾 30\.0 GB<\/span>/);
  assert.match(me, /--free:50\.0%;--safe-in:66\.7%/);
  assert.match(me, /<span class="tile-water" aria-hidden="true"><\/span>/, 'water with both safe and optional layers');
  assert.match(me, /aria-label="me 60\.0 GB 文件夹 可腾 30\.0 GB"/);
  p.element('homeTiles').mouseover(tileEv('folder:/Users/me'));
  const tip = strip(p.element('tileTip').innerHTML).replace(/\s+/g, ' ');
  assert.match(tip, /放心清 20\.0 GB 可选清 10\.0 GB 确认后清 5\.0 GB/);
  assert.doesNotMatch(tileHtml(p, 'unreadable:/Users/me/Library/Mail'), /has-free|tile-free/);
  assertQuiet(p);
  // 进到 me：docs 里只有可选清，整块按可选清的比例上色；没有可清内容的文件夹保持原样
  clickTile(p, 'folder:/Users/me');
  await tick();
  const docs = tileHtml(p, 'folder:/Users/me/docs');
  assert.match(docs, /可腾 10\.0 GB/);
  assert.match(docs, /--free:66\.7%;--safe-in:0\.0%/);
  assert.doesNotMatch(tileHtml(p, 'folder:/Users/me/docs').replace(/style="[^"]*"/, ''), /only-safe/);
});

test('space map navigation waits for cleanup and returns to the local dashboard', () => {
  const p = page();
  p.apply(payloadWith([]));
  for (const flag of ['scanning','running','exporting','rootBusy']) {
    p.state[flag] = true;
    p.element('openSpaceMap').click();
    p.state[flag] = false;
  }
  assert.deepEqual(p.navigations, []);
  p.element('openSpaceMap').click();
  assert.deepEqual(p.navigations, ['space-map.html']);
  assert.match(WEB('space-map.html'), /href="index\.html"/);
});
