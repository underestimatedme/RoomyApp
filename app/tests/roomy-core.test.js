const test = require('node:test');
const assert = require('node:assert/strict');

const {
  formatBytes,
  fromScan,
  layoutTreemap,
  filterNodes,
  SelectionModel,
  acceptScanEvent,
  reclaimTotals,
  selectedNodes,
  acceptPriorityEvent,
  mergePriorityCandidates,
  priorityCandidateCopy,
  formatSignedBytes,
  growthViewData,
  zoomViewportAt,
  panViewport,
  projectRect,
  removePathsFromTree,
} = require('../web/roomy-core.js');

test('zoom stays anchored to the pointer and clamps to map bounds', () => {
  const bounds = { width: 800, height: 600 };
  const zoomed = zoomViewportAt({ x: 0, y: 0, z: 1 }, { x: 600, y: 300 }, 2, bounds);
  assert.deepEqual(zoomed, { x: 300, y: 150, z: 2 });
  assert.deepEqual(projectRect({ x: 600, y: 300, width: 100, height: 100 }, zoomed),
    { x: 600, y: 300, width: 200, height: 200 });
  assert.deepEqual(zoomViewportAt(zoomed, { x: 600, y: 300 }, 0.01, bounds),
    { x: 0, y: 0, z: 1 });
  assert.deepEqual(zoomViewportAt({ x: 0, y: 0, z: 1 }, { x: 100, y: 100 }, 100, bounds).z, 8);
});

test('pan cannot expose empty space beyond the map', () => {
  const bounds = { width: 800, height: 600 };
  assert.deepEqual(panViewport({ x: 200, y: 100, z: 2 }, 100, -100, bounds),
    { x: 150, y: 150, z: 2 });
  assert.deepEqual(panViewport({ x: 0, y: 0, z: 2 }, 1000, 1000, bounds),
    { x: 0, y: 0, z: 2 });
  assert.deepEqual(panViewport({ x: 0, y: 0, z: 2 }, -1000, -1000, bounds),
    { x: 400, y: 300, z: 2 });
});

test('confirmed Trash paths disappear from the map without removing failed siblings', () => {
  const root = { path: '/home', size: 100, children: [
    { path: '/home/a', size: 60, children: [
      { path: '/home/a/gone', size: 20, children: [] },
      { path: '/home/a/keep', size: 40, children: [] },
    ] },
    { path: '/home/b', size: 40, children: [] },
  ] };
  assert.equal(removePathsFromTree(root, new Set(['/home/a/gone'])), 20);
  assert.equal(root.size, 80);
  assert.equal(root.children[0].size, 40);
  assert.deepEqual(root.children[0].children.map(node => node.path), ['/home/a/keep']);
  assert.equal(root.children[1].size, 40);
  const grouped = { size: 30, children: [{ size: 30, children: [
    { path: '/home/cache', size: 10, children: [] },
    { path: '/home/models', size: 20, children: [] },
  ] }] };
  assert.equal(removePathsFromTree(grouped, new Set(['/home/cache'])), 10);
  assert.equal(grouped.children[0].children.length, 1);
});

test('growth helpers preserve signed changes and empty history state', () => {
  assert.equal(formatSignedBytes(0), '0 B');
  assert.equal(formatSignedBytes(1536), '+1.54 KB');
  assert.equal(formatSignedBytes(-2 * 1024 ** 3), '−2.15 GB');
  assert.deepEqual(growthViewData(null), { available: false, increases: [], decreases: [] });

  const view = growthViewData({
    previousScannedAt: '2026-09-19T10:00:00Z', currentScannedAt: '2026-09-26T10:00:00Z',
    totalDeltaBytes: 40 * 1024 ** 3,
    increases: [{ path: '/Users/a/Models', name: 'Models', beforeBytes: 1,
      afterBytes: 2, deltaBytes: 40 * 1024 ** 3, kind: 'changed' }],
    decreases: [{ path: '/Users/a/Cache', name: 'Cache', beforeBytes: 2,
      afterBytes: 1, deltaBytes: -1024, kind: 'changed' }],
  });
  assert.equal(view.available, true);
  assert.equal(view.totalDelta, '+42.95 GB');
  assert.equal(view.increases[0].delta, '+42.95 GB');
  assert.equal(view.decreases[0].delta, '−1.02 KB');

  const rootOnly = growthViewData({ totalDeltaBytes: 1024, increases: [], decreases: [] });
  assert.equal(rootOnly.emptyTitle, '总占用发生了变化');
  assert.match(rootOnly.emptyCopy, /\+1.02 KB/);
});

test('priority reducer rejects stale generations and sequences', () => {
  const current = { generation: 8, sequence: 4 };
  assert.equal(acceptPriorityEvent({ generation: 7, sequence: 99 }, current, 8), false);
  assert.equal(acceptPriorityEvent({ generation: 8, sequence: 4 }, current, 8), false);
  assert.equal(acceptPriorityEvent({ generation: 8, sequence: 5 }, current, 8), true);
});

test('priority merge preserves lower bounds and backend selectability', () => {
  let state = mergePriorityCandidates(null, { generation: 3, sequence: 1,
    checkedRoots: 4, plannedRoots: 2, candidates: [
      { id: 'models', path: '/Users/a/models/', name: '模型', layer: 'models',
        state: 'scanning', observedAllocatedBytes: 200, files: 1, directories: 1 },
    ] });
  state = mergePriorityCandidates(state, { generation: 3, sequence: 2,
    checkedRoots: 4, plannedRoots: 2, candidates: [
      { id: 'models', path: '/Users/a/models', name: '模型', layer: 'models',
        state: 'scanning', observedAllocatedBytes: 150, files: 2, directories: 1 },
    ] });
  assert.equal(state.candidates[0].size, 200);
  assert.equal(state.candidates[0].selectable, false);
  assert.equal(state.candidates[0].copy, '已发现至少 200 B · 仍在统计');

  state = mergePriorityCandidates(state, { generation: 3, sequence: 3,
    checkedRoots: 4, plannedRoots: 2, candidates: [
      { id: 'models', path: '/Users/a/models', name: '模型', layer: 'models',
        state: 'complete', observedAllocatedBytes: 220, files: 2, directories: 1,
        cleanupItem: { path: '/Users/a/models', risk: 'green', undo: true,
          reclaimEstimate: { kind: 'exact', lower: 220, upper: 220 } } },
    ] });
  assert.equal(state.candidates[0].copy, '扫描完成');
  assert.equal(state.candidates[0].selectable, true);
});

test('cached and changed priority candidates remain visibly unselectable', () => {
  const cached = priorityCandidateCopy({ path: '/a/cache', name: '缓存', cached: true,
    state: 'complete', observedAllocatedBytes: 10,
    cleanupItem: { risk: 'green', undo: true } });
  const changed = priorityCandidateCopy({ path: '/a/changed', name: '变化',
    state: 'changed', observedAllocatedBytes: 20,
    cleanupItem: { risk: 'green', undo: true } });
  assert.equal(cached.copy, '来自缓存 · 正在验证');
  assert.equal(cached.selectable, false);
  assert.equal(changed.copy, '扫描期间发生变化');
  assert.equal(changed.selectable, false);
});

test('an honestly empty completed priority check has explicit empty copy', () => {
  const state = mergePriorityCandidates(null, { generation: 5, sequence: 1,
    checkedRoots: 12, plannedRoots: 0, candidates: [] });
  assert.equal(state.emptyCopy, '未发现高价值占用');
  const unresolved = mergePriorityCandidates(null, { generation: 5, sequence: 2,
    checkedRoots: 11, plannedRoots: 0, unresolvedRoots: 1, candidates: [] });
  assert.equal(unresolved.emptyCopy, '');
  const existingEmpty = mergePriorityCandidates(null, { generation: 5, sequence: 3,
    checkedRoots: 12, plannedRoots: 1, unresolvedRoots: 0, candidates: [
      { path: '/Users/a/empty', state: 'complete', observedAllocatedBytes: 0 },
    ] });
  assert.equal(existingEmpty.candidates[0].copy, '扫描完成');
});

test('report-only priority candidates disclose uncertainty and stay unselectable', () => {
  const value = mergePriorityCandidates(null, { generation: 1, sequence: 1,
    checkedRoots: 1, plannedRoots: 1, candidates: [{
    path: '/Users/a/large', state: 'reported', observedAllocatedBytes: 0,
    cleanupItem: null,
  }] });
  assert.equal(value.candidates[0].copy, '扫描完成 · 仅报告');
  assert.equal(value.candidates[0].selectable, false);
});

test('scan event reducer rejects stale generations and sequences', () => {
  const current = { generation: 4, sequence: 2 };
  assert.equal(acceptScanEvent({ generation: 4, sequence: 2 }, null), true);
  assert.equal(acceptScanEvent({ generation: 3, sequence: 99 }, current), false);
  assert.equal(acceptScanEvent({ generation: 4, sequence: 1 }, current), false);
  assert.equal(acceptScanEvent({ generation: 4, sequence: 3 }, current), true);
});

test('formatBytes keeps storage values readable', () => {
  assert.equal(formatBytes(0), '0 B');
  assert.equal(formatBytes(1.5 * 1024 ** 3), '1.61 GB');
  assert.equal(formatBytes(12 * 1024 ** 3), '12.88 GB');
});

test('filterNodes finds matching files below root categories', () => {
  const data = {
    kind: 'root',
    children: [{ id: 'dev', name: '开发', kind: 'layer', children: [
      { id: 'cache', name: 'Gradle caches', path: '/Users/a/.gradle/caches', kind: 'item' },
    ] }],
  };
  assert.deepEqual(filterNodes(data, 'gradle').map(node => node.id), ['cache']);
  assert.deepEqual(filterNodes(data.children[0], 'gradle').map(node => node.id), ['cache']);
});

test('fromScan preserves risk and derives disk totals', () => {
  const report = {
    machine: { diskTotal: 1000, diskFree: 250, diskUsed: 750 },
    layers: [{ key: 'cache', name: '开发缓存', items: [
      { name: 'DerivedData', path: '/Users/a/DerivedData', size: 200, risk: 'amber', undo: true, rule: 'Xcode', evidence: '14 天未使用', note: '', hard: '' },
      { name: 'Docker', path: '/Users/a/Docker', size: 100, risk: 'lock', undo: false, rule: 'Docker', evidence: '只报告', note: '请使用官方工具', hard: '不可撤销' },
    ] }],
  };

  const result = fromScan(report);
  assert.equal(result.disks[0].used, 750);
  assert.equal(result.root.children[0].size, 300);
  assert.equal(result.root.children[0].children[0].risk, 'amber');
  assert.equal(result.root.children[0].children[1].selectable, false);
});

test('actual cached report ingestion disables cleanup until validation', () => {
  const report = { complete: true, layers: [{ key: 'cache', name: '缓存', items: [
    { name: 'DerivedData', path: '/Users/a/DerivedData', size: 200,
      risk: 'green', undo: true },
  ] }] };
  const cached = fromScan(report, { cached: true });
  assert.equal(cached.root.children[0].children[0].cached, true);
  assert.equal(cached.root.children[0].children[0].selectable, false);
  assert.equal(fromScan(report).root.children[0].children[0].selectable, true);
  assert.equal(fromScan({ ...report, cached: true }).root.children[0].children[0].selectable,
    false, 'streamed native cache provenance must also disable cleanup');
});

test('fromScan uses the unified disk tree for version 2 reports', () => {
  const report = {
    version: 2,
    machine: { diskTotal: 1000, diskFree: 400, diskUsed: 600 },
    diskTree: { name: 'Home', path: '/Users/a', allocatedBytes: 300, tags: [], children: [
      { name: 'Documents', path: '/Users/a/Documents', allocatedBytes: 200, tags: ['document'], children: [], synthetic: false },
      { name: 'movie.mov', path: '/Users/a/movie.mov', allocatedBytes: 100, tags: ['media'], children: [], synthetic: false },
    ], synthetic: false },
    layers: [{ key: 'cache', name: '缓存', items: [{ name: 'ignored duplicate', path: '/Users/a/Documents', size: 200, risk: 'amber', undo: true }] }],
  };
  const result = fromScan(report);
  assert.equal(result.root.size, 300);
  assert.deepEqual(result.root.children.map(node => node.name), ['Documents', 'movie.mov']);
});

test('lifecycle events are scoped to the requested generation', () => {
  assert.equal(acceptScanEvent({ generation: 8, sequence: 1 }, { generation: 7, sequence: 99 }, 8), true);
  assert.equal(acceptScanEvent({ generation: 7, sequence: 100 }, { generation: 7, sequence: 99 }, 8), false);
});

test('layoutTreemap allocates larger items more area and stays in bounds', () => {
  const nodes = [
    { id: 'a', size: 60 },
    { id: 'b', size: 30 },
    { id: 'c', size: 10 },
  ];
  const boxes = layoutTreemap(nodes, { x: 0, y: 0, width: 1000, height: 600 }, 8);
  assert.equal(boxes.length, 3);
  const area = box => box.width * box.height;
  assert.ok(area(boxes[0]) > area(boxes[1]));
  assert.ok(area(boxes[1]) > area(boxes[2]));
  boxes.forEach(box => {
    assert.ok(box.x >= 0 && box.y >= 0);
    assert.ok(box.x + box.width <= 1000);
    assert.ok(box.y + box.height <= 600);
  });
});

test('SelectionModel rejects protected items and totals selected bytes', () => {
  const model = new SelectionModel();
  const safe = { id: 'safe', size: 40, selectable: true };
  const locked = { id: 'locked', size: 90, selectable: false };

  assert.equal(model.toggle(safe), true);
  assert.equal(model.toggle(locked), false);
  assert.equal(model.total([safe, locked]), 40);
  assert.deepEqual(model.ids(), ['safe']);
});

test('reclaim totals keep definite and shared bytes separate', () => {
  const totals = reclaimTotals([
    { reclaimEstimate: { kind: 'exact', lower: 100, upper: 100 } },
    { reclaimEstimate: { kind: 'shared', lower: 0, upper: 250 } },
    { reclaimEstimate: { kind: 'range', lower: 40, upper: 90 } },
  ]);
  assert.deepEqual(totals, { exact: 140, possibleAdditional: 300 });
});

test('selected nodes resolve through recursive directory trees', () => {
  const root = { id: 'root', children: [{ id: 'dir', children: [{ id: 'candidate', children: [] }] }] };
  const selection = new SelectionModel(['candidate']);
  assert.deepEqual(selectedNodes(selection, root).map(node => node.id), ['candidate']);
});

test('selectable cleanup directories retain cleanup actions', () => {
  const report = {
    version: 2, machine: {},
    diskTree: { entryID: 0, name: 'Home', path: '/Users/a', allocatedBytes: 100, children: [
      { entryID: 1, name: 'node_modules', path: '/Users/a/project/node_modules', allocatedBytes: 100,
        children: [{ entryID: 2, name: 'pkg', path: '/Users/a/project/node_modules/pkg', allocatedBytes: 100, children: [] }] },
    ] },
    layers: [{ key: 'cache', name: '缓存', items: [{ name: 'node_modules',
      path: '/Users/a/project/node_modules', size: 100, risk: 'green', undo: true }] }],
  };
  const candidate = fromScan(report).root.children[0];
  assert.equal(candidate.kind, 'item');
  assert.equal(candidate.selectable, true);
  assert.equal(candidate.children.length, 1);
});


test('storage units match macOS decimal capacity with two decimal places', () => {
  assert.equal(formatBytes(494384795648), '494.38 GB');
  assert.equal(formatBytes(1000), '1 KB');
  assert.equal(formatBytes(1000000), '1 MB');
  assert.equal(formatBytes(1000000000), '1 GB');
  assert.equal(formatBytes(1000000000000), '1 TB');
  assert.equal(formatBytes(999999), '1 MB');
  assert.equal(formatBytes(NaN), '0 B');
});
