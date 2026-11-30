const test = require('node:test');
const assert = require('node:assert/strict');
const core = require('../web/cleanup-core.js');
const row = (id, tier, extra = {}) => ({ id, tier, title: id, size: 10, selectable: true,
  reversible: true, risk: 'green', defaultChecked: true, ...extra });

test('legacy and unknown tiers stay review-only for automatic selection', () => {
  assert.equal(typeof core.entryTier, 'function');
  for (const tier of [undefined, null, 'future', 1]) {
    const entry = row('legacy', tier);
    assert.equal(core.entryTier(entry), 'review');
    assert.equal(core.mergeChecked([entry], new Set(), new Set()).size, 0);
    assert.equal(core.freshChecked([entry], new Set(), new Set()).size, 0);
  }
  assert.deepEqual([...core.mergeChecked([row('old', 'obsolete'), row('cache', 'rebuildable')], new Set(), new Set())], ['old']);
  assert.equal(core.mergeChecked([row('locked', 'locked', { selectable: false, defaultChecked: false })], new Set(), new Set()).size, 0);
  assert.deepEqual([...core.mergeChecked([row('tool', 'obsolete', { reversible: false, risk: 'amber' })], new Set(), new Set())], ['tool']);
});

test('new scan recalculates untouched defaults while retaining deliberate manual choices', () => {
  const entries = [row('auto', 'rebuildable'), row('manual', 'rebuildable')];
  const checked = core.mergeChecked(entries, new Set(['auto', 'manual']), new Set(['auto', 'manual']), new Set(['manual']));
  assert.deepEqual([...checked], ['manual']);
});

const { isDefaultSelected, CLEANUP_TIERS } = core;

test('A 档不可撤回项默认勾选', () => {
  assert.equal(isDefaultSelected({ tier: 'obsolete', defaultChecked: true, selectable: true, reversible: false, risk: 'amber' }), true);
  assert.equal(isDefaultSelected({ tier: 'locked', defaultChecked: true, selectable: true }), false);
  assert.equal(isDefaultSelected({ tier: 'obsolete', defaultChecked: true, selectable: true, userProtected: true }), false);
  assert.equal(isDefaultSelected({ tier: 'obsolete', defaultChecked: false, selectable: true }), false);
  assert.equal(isDefaultSelected({ tier: 'rebuildable', defaultChecked: true, selectable: true }), false);
});

test('四档标题与顺序，且各带 blurb', () => {
  assert.deepEqual(CLEANUP_TIERS.map(t => [t.key, t.title]),
    [['obsolete', '放心清'], ['rebuildable', '可选清'], ['review', '确认后清'], ['locked', '不能删']]);
  for (const t of CLEANUP_TIERS) assert.ok(t.blurb && t.blurb.length > 0);
  assert.equal(core.entryTier({ tier: 'locked' }), 'locked');
});

test('verifiedBytes 只含 A/B 档可选项的路径并集', () => {
  const e = (path, tier, extra = {}) => ({ path, tier, size: 10, selectable: true, ...extra });
  assert.equal(core.verifiedBytes([e('/a', 'obsolete'), e('/b', 'rebuildable'), e('/a/x', 'obsolete'),
    e('/c', 'review'), e('/d', 'locked', { selectable: false }), e('/f', 'obsolete', { estimateIsApprox: true })]), 20);
});

test('tierMoveTargets 把不能删、已保护和安全保留的项放进 skipped', () => {
  assert.equal(typeof core.tierMoveTargets, 'function');
  const entries = [row('a', 'rebuildable'), row('b', 'locked', { selectable: false }),
    row('c', 'obsolete', { userProtected: true }), row('d', 'review', { safetyHold: true }), row('e', 'review')];
  const { movable, skipped } = core.tierMoveTargets(entries);
  assert.deepEqual(movable.map(x => x.id), ['a', 'e']);
  assert.deepEqual(skipped.map(x => x.id), ['b', 'c', 'd']);
  assert.deepEqual(core.tierMoveTargets([]), { movable: [], skipped: [] });
});

test('verifiedBytes: A+B selectable rows, nested paths once, estimates and protected rows left out, pathless rows added', () => {
  const v = core.verifiedBytes([
    { id: 'a', path: '/a', size: 10, tier: 'obsolete', selectable: true },
    { id: 'ax', path: '/a/x', size: 4, tier: 'obsolete', selectable: true },
    { id: 'b', path: '/b', size: 5, tier: 'rebuildable', selectable: true },
    { id: 'approx', path: '/c', size: 7, tier: 'obsolete', selectable: true, estimateIsApprox: true },
    { id: 'docker', size: 3, tier: 'obsolete', selectable: true },
    { id: 'review', path: '/d', size: 100, tier: 'review', selectable: true },
    { id: 'protected', path: '/e', size: 50, tier: 'obsolete', selectable: true, userProtected: true },
    { id: 'locked', path: '/f', size: 9, tier: 'obsolete', selectable: false },
  ]);
  assert.equal(v, 18);
});

test('demo data shows locked items once, in 不能删, like a real scan', () => {
  const demo = core.demoPayload();
  const locked = demo.entries.filter(e => core.entryTier(e) === 'locked');
  assert.ok(locked.length > 0, 'demo has a 不能删 example');
  assert.ok(locked.every(e => !e.selectable && !e.defaultChecked && e.lockReason));
  assert.equal(demo.protected.count, 0, 'locked items are not counted again in the protected row');
});
