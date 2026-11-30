const test = require('node:test');
const assert = require('node:assert/strict');
const { formatBytes, mergeChecked, resultText, purgeConfirmText, purgeLabel, stageText, cacheBanner, freshChecked, listUpdate, confirmationPlan, canConfirm, unionBytes } = require('../web/cleanup-core.js');

const e = (id, size, o = {}) => ({ id, size, title: id, evidence: '', actionLabel: '进废纸篓', reversible: true,
  risk: 'green', tier: 'obsolete', selectable: true, defaultChecked: true, estimateIsApprox: false, source: 'rule', ...o });

test('formatBytes uses decimal units like Finder', () => {
  assert.equal(formatBytes(0), '0 B');
  assert.equal(formatBytes(999), '999 B');
  assert.equal(formatBytes(1_500_000), '1.5 MB');
  assert.equal(formatBytes(52_300_000_000), '52.3 GB');
  assert.equal(formatBytes(1_200_000_000_000), '1.2 TB');
});

test('mergeChecked applies defaults only to entries not seen before', () => {
  const entries = [e('a', 1), e('b', 1, { defaultChecked: false }), e('c', 1)];
  const known = new Set(['a']);
  const checked = mergeChecked(entries, new Set(), known);
  assert.deepEqual([...checked].sort(), ['c'], 'a was seen and unchecked by the user; b is not default');
  assert.deepEqual([...known].sort(), ['a', 'b', 'c']);
});

test('mergeChecked drops ids that disappeared or became unselectable', () => {
  const checked = mergeChecked([e('a', 1, { selectable: false })], new Set(['a', 'gone']), new Set(['a']));
  assert.equal(checked.size, 0);
});

test('resultText reports trashed bytes separately from the measured disk change', () => {
  assert.equal(resultText({ trashed: 80_900_000_000, freed: 2_000_000_000 }),
    '已移到废纸篓 80.9 GB（清空废纸篓后释放） · 磁盘实际多出 2.0 GB');
  assert.equal(resultText({ trashed: 0, freed: 2_000_000_000 }), '磁盘实际多出 2.0 GB');
});

test('purge texts name only what 腾地儿 moved to the Trash', () => {
  assert.equal(purgeLabel({ count: 0, size: 0 }), null);
  assert.equal(purgeLabel({ count: 52, size: 74_300_000_000 }), '永久删除腾地儿移进废纸篓的 52 项（74.3 GB）');
  assert.equal(purgeConfirmText({ count: 52, size: 74_300_000_000 }),
    '永久删除由腾地儿移进废纸篓的 52 项（约 74.3 GB）？废纸篓里的其他东西不会动。此操作不可撤销。');
});


test('stageText shows each stage, then the total time (no 看不懂的大目录 stage any more)', () => {
  assert.equal(stageText({}), '');
  assert.equal(stageText({ discover: { state: 'done', seconds: 3.2 }, measure: { state: 'running' } }),
    '✓ 发现 3 秒 · ◌ 统计大小… · 组装');
  assert.equal(stageText({ discover: { state: 'done', seconds: 0.2 }, measure: { state: 'done', seconds: 14.6 },
    assemble: { state: 'done', seconds: 2.1 } }), '扫描用时 17 秒');
});

test('cacheBanner says how old the cached list is', () => {
  const now = new Date('2026-10-03T10:00:00Z');
  assert.equal(cacheBanner(null, now), '');
  assert.equal(cacheBanner('2026-10-03T09:59:40Z', now), '上次扫描于刚刚 · 正在刷新');
  assert.equal(cacheBanner('2026-10-03T09:48:00Z', now), '上次扫描于 12 分钟前 · 正在刷新');
  assert.equal(cacheBanner('2026-10-03T07:00:00Z', now), '上次扫描于 3 小时前 · 正在刷新');
  assert.equal(cacheBanner('2026-09-30T10:00:00Z', now), '上次扫描于 3 天前 · 正在刷新');
});

test('freshChecked: only what the user touched carries over from the cached list', () => {
  const fresh = [e('was', 1, { defaultChecked: false, risk: 'amber' }), e('mine', 1, { defaultChecked: false }), e('new', 1)];
  const checked = new Set(['was', 'mine']);       // 'was' 来自缓存的默认勾选，'mine' 是用户自己勾的
  const out = freshChecked(fresh, checked, new Set(['mine']));
  assert.deepEqual([...out].sort(), ['mine', 'new']);
});

test('listUpdate: cached and rescanning lists are stale; only a newer generation clears it', () => {
  assert.deepEqual(listUpdate({ generation: 0, stale: false }, { fromCache: true }), { accept: true, stale: true });
  assert.deepEqual(listUpdate({ generation: 3, stale: true }, { generation: 2 }), { accept: false, stale: true });
  assert.deepEqual(listUpdate({ generation: 3, stale: true }, { generation: 4 }), { accept: true, stale: false });
  assert.deepEqual(listUpdate({ generation: 4, stale: false }, { generation: 4 }), { accept: true, stale: false });
  assert.deepEqual(listUpdate({ generation: 4, stale: true }, { generation: 4 }), { accept: true, stale: true });
});

test('确认面板拆分并要求逐项确认 C 档', () => {
  const entries = [{ id: 'a', tier: 'obsolete', size: 5, selectable: true, reversible: false },
    { id: 'c', tier: 'review', size: 2, selectable: true, reversible: false, title: 'node:14' }];
  const plan = confirmationPlan(entries, new Set(['a', 'c']));
  assert.deepEqual([plan.trashBytes, plan.permanentBytes], [0, 7]);
  assert.deepEqual(plan.reviewItems, [{ id: 'c', title: 'node:14', size: 2, reversible: false }]);
  assert.equal(canConfirm(plan, new Set(['c'])), false);
  assert.equal(canConfirm(plan, new Set(['c', 'c:permanent'])), true);
});

test('确认计划只统计可选、未保护、非 locked 的选中项，可撤回的 C 档项只需勾选一次', () => {
  const entries = [
    { id: 't', tier: 'rebuildable', size: 10, selectable: true, reversible: true, estimateIsApprox: true },
    { id: 'r', tier: 'review', size: 3, selectable: true, reversible: true, title: 'wt' },
    { id: 'p', tier: 'obsolete', size: 100, selectable: true, userProtected: true },
    { id: 'l', tier: 'locked', size: 200, selectable: true },
    { id: 'n', tier: 'obsolete', size: 400, selectable: false },
    { id: 'u', tier: 'obsolete', size: 800, selectable: true, reversible: true }];
  const plan = confirmationPlan(entries, new Set(['t', 'r', 'p', 'l', 'n']));
  assert.deepEqual([plan.trashBytes, plan.permanentBytes, plan.approx], [13, 0, true]);
  assert.deepEqual(plan.reviewItems.map(i => i.id), ['r']);
  assert.equal(canConfirm(plan, new Set()), false);
  assert.equal(canConfirm(plan, new Set(['r'])), true);
  assert.equal(canConfirm(confirmationPlan([], new Set()), new Set()), true);
});

test('resultText names permanent deletion as its own part', () => {
  assert.equal(resultText({ trashed: 1_000_000_000, permanent: 2_000_000_000, freed: 3_000_000_000 }),
    '已移到废纸篓 1.0 GB（清空废纸篓后释放） · 已永久删除 2.0 GB · 磁盘实际多出 3.0 GB');
});

test('unionBytes counts nested and duplicate-slash paths once', () => {
  assert.equal(unionBytes([{ path: '/a', size: 10 }, { path: '/a/b/', size: 4 }, { path: '//c', size: 1 }]), 11);
});

test('unionBytes ignores rows without a string path and treats /a and /ab as unrelated', () => {
  assert.equal(unionBytes([{ size: 5 }, { path: 7, size: 5 }, { path: null, size: 5 }, { path: '/a', size: 10 }]), 10);
  assert.equal(unionBytes([{ path: '/a', size: 10 }, { path: '/ab', size: 3 }, { path: '/a/b', size: 1 }]), 13);
});

// ---- final review: one selection predicate pair, deduped confirmation ----
const Core = require('../web/cleanup-core.js');

test('canPick / canGroupPick are the one predicate pair: held entries are individually pickable, not group-pickable', () => {
  assert.equal(typeof Core.canPick, 'function');
  assert.equal(typeof Core.canGroupPick, 'function');
  assert.equal(Core.canPick(e('a', 1)), true);
  assert.equal(Core.canPick(e('l', 1, { tier: 'locked' })), false, 'locked tier even when native says selectable');
  assert.equal(Core.canPick(e('p', 1, { userProtected: true })), false);
  assert.equal(Core.canPick(e('u', 1, { selectable: false })), false);
  const held = e('h', 1, { tier: 'review', safetyHold: true, defaultChecked: false });
  assert.equal(Core.canPick(held), true);
  assert.equal(Core.canGroupPick(held), false);
  assert.equal(Core.canGroupPick(e('a', 1)), true);
  assert.equal(Core.canGroupPick(e('l', 1, { tier: 'locked' })), false);
});

test('mergeChecked and freshChecked drop checked ids that are no longer pickable, keep held ones', () => {
  const rows = [e('a', 1, { tier: 'locked' }), e('b', 1, { userProtected: true }), e('h', 1, { tier: 'review', safetyHold: true })];
  const ids = () => new Set(['a', 'b', 'h']);
  assert.deepEqual([...mergeChecked(rows, ids(), ids(), ids())], ['h']);
  assert.deepEqual([...freshChecked(rows, ids(), ids())], ['h']);
});

test('confirmationPlan dedupes nested entries under the outermost selected path (its bucket)', () => {
  const rows = [e('p', 10e9, { path: '/x/p' }), e('c', 4e9, { path: '/x/p/c' }), e('d', 3e9, { reversible: false })];
  const plan = confirmationPlan(rows, new Set(['p', 'c', 'd']));
  assert.deepEqual([plan.trashBytes, plan.permanentBytes], [10e9, 3e9]);
  assert.equal(plan.trashBytes + plan.permanentBytes, Core.dedupedBytes(rows), 'sheet total equals the deduped selection');
  const mixed = [e('p', 10e9, { path: '/x/p', reversible: false }), e('c', 4e9, { path: '/x/p/c' })];
  const m = confirmationPlan(mixed, new Set(['p', 'c']));
  assert.deepEqual([m.trashBytes, m.permanentBytes], [0, 10e9], 'the child counts in its permanent ancestor');
  const only = confirmationPlan(mixed, new Set(['c']));
  assert.deepEqual([only.trashBytes, only.permanentBytes], [4e9, 0], 'a child selected alone keeps its own bucket');
});

test('confirmationPlan includes a held C item for per-item confirmation and still skips locked tiers', () => {
  const rows = [e('h', 2e9, { path: '/x/h', tier: 'review', safetyHold: true }), e('l', 5e9, { path: '/x/l', tier: 'locked' })];
  const plan = confirmationPlan(rows, new Set(['h', 'l']));
  assert.equal(plan.trashBytes, 2e9);
  assert.deepEqual(plan.reviewItems.map(i => i.id), ['h']);
});
